import CobbleMLModels
import Foundation
import Hummingbird
import ImageIO
import NIOCore
import SmithCore
import SmithMLContract

/// All initial loads and predictions use the listener's compute lane. Health and eviction stay independent.
actor ListenerClassifier {
    private let lane: SerialExecutionLane
    private let load: @Sendable () async throws -> any WarmD3Classifying
    private var backend: (any WarmD3Classifying)?

    init(lane: SerialExecutionLane, load: @escaping @Sendable () async throws -> any WarmD3Classifying) {
        self.lane = lane
        self.load = load
    }

    var bucketIdleTimes: [D3BucketID: Duration] {
        get async { await backend?.bucketIdleTimes ?? [:] }
    }

    func evictExpiredBuckets() async {
        await backend?.evictExpiredBuckets()
    }

    func classify(_ request: D3ClassifyRequest, image: CGImage?, offline: Bool) async throws -> ClassifyResult {
        try await lane.run {
            try await D3MiniClassifier.$requestIsOffline.withValue(offline) {
                try await self.model().classify(request, image: image)
            }
        }
    }

    private func model() async throws -> any WarmD3Classifying {
        if let backend { return backend }
        do {
            let model = try await load()
            backend = model
            return model
        } catch {
            throw LoadFailure(cause: error)
        }
    }

    /// Loading shared assets fails the entire request. Prediction failures belong to individual items.
    struct LoadFailure: Error {
        let cause: any Error
    }
}

struct ClassifyRoutes: Sendable {
    static let maxBodyBytes = 16 * 1_024 * 1_024
    let classifier: ListenerClassifier

    func register(on router: Router<BasicRequestContext>) {
        router.post("/v1/classify") { request, _ in try await serve(request) }
    }

    private func serve(_ request: Request) async throws -> Response {
        var request = request
        if let declared = request.headers[.contentLength].flatMap(Int.init), declared > Self.maxBodyBytes {
            return ListenerRoutes.tooLarge(limit: Self.maxBodyBytes)
        }
        do {
            let buffer = try await request.collectBody(upTo: Self.maxBodyBytes)
            let body = try ClassifyBody(Data(buffer.readableBytesView))
            let results = try await runBatch(body)
            return ListenerReply.json(["results": results])
        } catch is NIOTooManyBytesError {
            return ListenerRoutes.tooLarge(limit: Self.maxBodyBytes)
        } catch let error as SmithError {
            return ListenerRoutes.failure(for: error).response
        }
    }

    private struct QueuedItem {
        let index: Int
        let id: String?
        let item: D3ClassifyRequest
        let image: CGImage?
    }

    private func runBatch(_ body: ClassifyBody) async throws -> [ClassifyBatchResultItem] {
        var results = [ClassifyBatchResultItem?](repeating: nil, count: body.items.count)
        var runnable: [QueuedItem] = []
        for (index, raw) in body.items.enumerated() {
            let id = raw?["id"] as? String
            do {
                let (item, image) = try body.input(raw)
                runnable.append(QueuedItem(index: index, id: id, item: item, image: image))
            } catch {
                if !body.isBatch { throw error }
                results[index] = .init(id: id, error: error)
            }
        }
        // Group text before vision and shortest text first so mixed-length batches do not thrash D3 buckets.
        runnable.sort { lhs, rhs in
            let lhsVision = lhs.image != nil
            let rhsVision = rhs.image != nil
            if lhsVision != rhsVision { return !lhsVision }
            if lhs.item.text.utf8.count != rhs.item.text.utf8.count {
                return lhs.item.text.utf8.count < rhs.item.text.utf8.count
            }
            return lhs.index < rhs.index
        }
        for entry in runnable {
            do {
                let answer = try await classifier.classify(
                    entry.item, image: entry.image, offline: body.defaults.offline == true
                )
                results[entry.index] = .init(id: entry.id, result: answer)
            } catch let failure as ListenerClassifier.LoadFailure {
                throw failure.cause
            } catch {
                if !body.isBatch { throw error }
                results[entry.index] = .init(id: entry.id, error: error)
            }
        }
        return results.compactMap { $0 }
    }
}

private struct ClassifyBody {
    struct Defaults: Decodable {
        let schema: ClassifySchemaKind?
        let question: String?
        let options: JSONValue?
        let offline: Bool?
    }

    let defaults: Defaults
    let optionsJSON: String?
    let items: [[String: Any]?]
    let isBatch: Bool

    private static let defaultsKeys: Set<String> = ["schema", "question", "options", "offline"]
    private static let itemKeys: Set<String> = ["id", "schema", "question", "options", "text", "imageBase64"]

    init(_ data: Data) throws {
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Self.invalid("invalid_json", "Send a classification item or an object with an items array.")
        }
        if let batch = object.removeValue(forKey: "items") {
            try Self.checkKeys(object, allowed: Self.defaultsKeys)
            guard let list = batch as? [Any], (1...ClassifyBatchInput.maxItems).contains(list.count) else {
                throw Self.invalid("invalid_input", "items must contain between 1 and 500 classification items.")
            }
            items = list.map { $0 as? [String: Any] }
            isBatch = true
        } else {
            let offline = object.removeValue(forKey: "offline")
            items = [object]
            object = [:]
            object["offline"] = offline
            isBatch = false
        }
        // Refuse path fields before any prediction, including when nested in a batch.
        for case let item? in items { try Self.checkKeys(item, allowed: Self.itemKeys) }
        let header = try JSONSerialization.data(withJSONObject: object)
        guard let defaults = try? JSONDecoder().decode(Defaults.self, from: header) else {
            throw Self.invalid("invalid_input", "Invalid classification defaults.")
        }
        self.defaults = defaults
        optionsJSON = try defaults.options.flatMap { String(bytes: try JSONEncoder().encode($0), encoding: .utf8) }
    }

    func input(_ raw: [String: Any]?) throws -> (D3ClassifyRequest, CGImage?) {
        guard let raw else { throw Self.invalid("invalid_classify_item", "Each item must be a JSON object.") }
        let image: CGImage?
        if let encoded = raw["imageBase64"] {
            guard let encoded = encoded as? String, let data = Data(base64Encoded: encoded),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw Self.invalid("image_unreadable", "imageBase64 must contain a supported image encoded as base64.")
            }
            image = decoded
        } else {
            image = nil
        }
        let item = try ClassifyBatchInput.item(
            raw, defaultSchema: defaults.schema, defaultOptions: optionsJSON,
            defaultQuestion: defaults.question, hasImageBytes: image != nil
        )
        return (D3ClassifyRequest(options: item.options, question: item.question, text: item.text), image)
    }

    private static func checkKeys(_ object: [String: Any], allowed: Set<String>) throws {
        guard Set(object.keys).isSubset(of: allowed) else {
            throw invalid("unknown_field", "Unsupported classification field. Send text or imageBase64 bytes.")
        }
    }

    private static func invalid(_ code: String, _ message: String) -> SmithError {
        SmithError(code: code, message: message, exitCode: .usageError)
    }
}
