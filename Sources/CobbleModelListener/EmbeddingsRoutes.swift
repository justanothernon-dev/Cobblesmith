import CobbleAudioRuntime
import CobbleMLModels
import Darwin
import Foundation
import HTTPTypes
import Hummingbird
import NIOCore
import SmithCore
import SmithMLContract

/// The body of `POST /v1/embeddings`: text only. Any key outside the OpenAI embeddings fields the listener
/// understands is refused, so a request can never name a file for the listener to read.
struct EmbeddingsRequest: Equatable {
    static let allowedKeys: Set<String> = ["input", "model", "encoding_format", "user"]

    let texts: [String]
    let model: String?

    static func parse(_ data: Data) throws(ListenerFailure) -> EmbeddingsRequest {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw invalid("invalid_json", "Send a JSON object with an input string or array of strings.")
        }
        let unknown = Set(object.keys).subtracting(allowedKeys).sorted()
        guard unknown.isEmpty else {
            throw invalid(
                "unknown_field",
                "Unsupported field(s): \(unknown.joined(separator: ", ")). Send text in input; "
                    + "the Model Listener reads no files."
            )
        }
        let texts: [String]
        switch object["input"] {
        case let text as String: texts = [text]
        case let list as [String]: texts = list
        default: throw invalid("invalid_input", "input must be a string or an array of strings.")
        }
        guard !texts.isEmpty else { throw invalid("invalid_input", "input needs at least one string.") }
        if let format = object["encoding_format"], format as? String != "float" {
            throw invalid("unsupported_encoding_format", "encoding_format must be float.")
        }
        switch object["model"] {
        case nil, is NSNull: return EmbeddingsRequest(texts: texts, model: nil)
        case let model as String: return EmbeddingsRequest(texts: texts, model: model)
        default: throw invalid("invalid_model", "model must be a string.")
        }
    }

    private static func invalid(_ code: String, _ message: String) -> ListenerFailure {
        ListenerFailure(status: .badRequest, code: code, message: message)
    }
}

/// The OpenAI-compatible reply to `POST /v1/embeddings`.
struct EmbeddingsReply: Encodable {
    struct Item: Encodable {
        let object = "embedding"
        let index: Int
        let embedding: [Float]
    }

    let object = "list"
    let model: String
    let data: [Item]
    let usage: [String: Int]

    init(_ batch: EmbeddedTextBatch) {
        model = batch.modelID
        data = batch.vectors.enumerated().map { Item(index: $0.offset, embedding: $0.element) }
        usage = ["prompt_tokens": batch.promptTokens, "total_tokens": batch.promptTokens]
    }
}

/// The flat reply to `GET /health`.
struct ListenerHealth: Encodable {
    struct LoadedModel: Encodable {
        let id: String
        let computeUnits: String
        let idleSeconds: Int
    }

    let status = "ok"
    let version: String
    let commit: String
    let pid: Int32
    let uptimeSeconds: Int
    let residentBytes: UInt64
    let idleSecondsRemaining: Int
    let traits: [String]
    let compilingModels: [String]
    let loadedModels: [LoadedModel]
}

/// One entry of `GET /v1/models`.
struct ListenerModel: Encodable {
    let id: String
    let object = "model"
    let created = 0
    let ownedBy: String
    let revision: String?
    let cached: Bool

    private enum CodingKeys: String, CodingKey {
        case id, object, created, revision, cached
        case ownedBy = "owned_by"
    }
}

/// The OpenAI-compatible reply to `GET /v1/models`, with each model's pinned Hugging Face revision.
struct ListenerModelList: Encodable {
    let object = "list"
    let data: [ListenerModel]

    /// Every pinned Core ML model, then models found on disk that the manifest does not pin.
    init(cachedModelIDs: [String]) {
        let cached = Set(cachedModelIDs)
        let pinned = ModelManifest.allBundles.map {
            ListenerModel(id: $0.id, ownedBy: $0.repository, revision: $0.revision, cached: cached.contains($0.id))
        }
        let pinnedIDs = Set(pinned.map(\.id))
        let others = cached.subtracting(pinnedIDs).sorted().map {
            ListenerModel(id: $0, ownedBy: "local", revision: nil, cached: true)
        }
        data = pinned + others
    }
}

/// The listener's embedding and status routes. Every one is compute-only: text in, vectors or status out.
struct ListenerRoutes: Sendable {
    /// Far above any real embedding batch, and small enough that a stray upload is refused early.
    static let maxBodyBytes = 8 * 1024 * 1024
    static let windowedHeader = HTTPField.Name("X-Embedding-Windowed")

    let embeddings: TextEmbeddingService
    let configuration: ModelListenerConfiguration
    let isCompilingEmbeddings: @Sendable () async -> Bool
    let cachedModelIDs: @Sendable () -> [String]
    let loadedAudioModelIDs: @Sendable () async -> [String]
    let classifier: ListenerClassifier
    let activity: ListenerActivity

    func register(on router: Router<BasicRequestContext>) {
        router.add(middleware: ListenerSecurityMiddleware())
        router.post("/v1/embeddings") { request, _ in try await embed(request) }
        router.get("/health") { _, _ in ListenerReply.json(await health()) }
        router.get("/v1/models") { _, _ in ListenerReply.json(ListenerModelList(cachedModelIDs: cachedModelIDs())) }
    }

    private func embed(_ request: Request) async throws -> Response {
        var request = request
        if let declared = request.headers[.contentLength].flatMap({ Int($0) }), declared > Self.maxBodyBytes {
            return Self.tooLarge(limit: Self.maxBodyBytes)
        }
        let parsed: EmbeddingsRequest
        do {
            let body = try await request.collectBody(upTo: Self.maxBodyBytes)
            parsed = try EmbeddingsRequest.parse(Data(body.readableBytesView))
        } catch let failure as ListenerFailure {
            return failure.response
        } catch is NIOTooManyBytesError {
            return Self.tooLarge(limit: Self.maxBodyBytes)
        }
        let servedModel = ModelManifest.embeddingGemma2Text
        if let model = parsed.model, model != servedModel.id, model != servedModel.repoSlug {
            return ListenerFailure(
                status: .notFound, code: "model_not_found",
                message: "Unknown embedding model '\(model)'. This listener serves \(servedModel.id)."
            ).response
        }
        if await isCompilingEmbeddings() {
            var response = ListenerFailure(
                status: .serviceUnavailable, code: "model_compiling",
                message: "\(servedModel.id) is still compiling. Retry after the Retry-After delay."
            ).response
            response.headers[.retryAfter] = "\(configuration.retryAfterSeconds)"
            return response
        }
        let batch: EmbeddedTextBatch
        do {
            // Each string reaches the tokenizer exactly as sent; the caller owns any task prefix.
            batch = try await embeddings.embed(texts: parsed.texts)
        } catch let error as SmithError {
            return Self.failure(for: error).response
        }
        activity.recordEmbeddings(modelID: batch.modelID)
        var response = ListenerReply.json(EmbeddingsReply(batch))
        if batch.windowed, let name = Self.windowedHeader { response.headers[name] = "true" }
        return response
    }

    static func failure(for error: SmithError) -> ListenerFailure {
        let status: HTTPResponse.Status = switch (error.code, error.exitCode) {
        case ("capability_not_built", _): .notImplemented
        case (_, .usageError): .badRequest
        case (_, .notFound): .notFound
        default: .internalServerError
        }
        return ListenerFailure(status: status, code: error.code, message: error.message)
    }

    static func tooLarge(limit: Int) -> Response {
        var response = ListenerFailure(
            status: .contentTooLarge,
            code: "payload_too_large",
            message: "The request body is larger than the \(limit / 1_048_576) MB this route accepts."
        ).response
        response.headers[.connection] = "close"
        return response
    }

    private func health() async -> ListenerHealth {
        let snapshot = activity.snapshot()
        let modelID = snapshot.servedModelID ?? ModelManifest.embeddingGemma2TextModelID
        let loaded = await embeddings.isLoaded
        let loading = await embeddings.isLoading
        let embeddingModels = loaded ? [
            ListenerHealth.LoadedModel(
                id: modelID, computeUnits: "cpuAndNeuralEngine",
                idleSeconds: Self.wholeSeconds(snapshot.embeddingsIdle ?? snapshot.uptime)
            )
        ] : []
        let audioModels = await loadedAudioModelIDs().map {
            ListenerHealth.LoadedModel(
                id: $0, computeUnits: "cpuAndNeuralEngine",
                idleSeconds: Self.wholeSeconds(snapshot.audioIdle[$0] ?? snapshot.uptime)
            )
        }
        let buckets = await classifier.bucketIdleTimes.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            ListenerHealth.LoadedModel(
                id: $0.key.rawValue, computeUnits: "cpuAndGPU", idleSeconds: Self.wholeSeconds($0.value)
            )
        }
        return ListenerHealth(
            version: SmithCore.version,
            commit: SmithCore.buildCommit,
            pid: getpid(),
            uptimeSeconds: Self.wholeSeconds(snapshot.uptime),
            residentBytes: Self.residentBytes(),
            idleSecondsRemaining: max(0, Self.wholeSeconds(configuration.idleTimeout - snapshot.idle)),
            traits: AudioRuntimeCapabilities.traits,
            compilingModels: loading ? [modelID] : [],
            loadedModels: embeddingModels + audioModels + buckets
        )
    }

    private static func wholeSeconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds)
    }

    private static func residentBytes() -> UInt64 {
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? usage.ri_resident_size : 0
    }
}

/// Answers "is the embedding model still compiling?" for a live listener. A request that finds the model
/// not yet compiled on disk starts one background load and is told to retry, instead of holding its
/// connection open through a compile that can outlast a client's timeout.
public actor EmbeddingsColdCompile {
    private enum Phase {
        case idle
        case compiling
        case failed
    }

    private let service: TextEmbeddingService
    private let isCompiledOnDisk: @Sendable () -> Bool
    private var phase = Phase.idle

    public init(service: TextEmbeddingService, isCompiledOnDisk: @escaping @Sendable () -> Bool) {
        self.service = service
        self.isCompiledOnDisk = isCompiledOnDisk
    }

    public func isCompiling() async -> Bool {
        switch phase {
        case .compiling:
            if await service.isLoaded {
                phase = .idle
                return false
            }
            return true
        case .failed:
            // The background load failed, so this request runs the load itself and reports why.
            phase = .idle
            return false
        case .idle:
            break
        }
        if await service.isLoaded { return false }
        guard case .idle = phase else { return true }
        if isCompiledOnDisk() { return false }
        phase = .compiling
        Task {
            let succeeded = await (try? service.preload()) != nil
            finish(succeeded: succeeded)
        }
        return true
    }

    private func finish(succeeded: Bool) {
        phase = succeeded ? .idle : .failed
    }
}
