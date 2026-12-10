import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("cobble classify --jsonl batches")
struct D3BatchClassifierTests {
    @Test("S-01: ten mixed items load each bucket once, run grouped by bucket, and answer in input order")
    func groupsByBucketAndKeepsInputOrder() async throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("invented".utf8).write(to: directory.appendingPathComponent("scan.png"))
        // The stand-in reads a line's text as its prompt's token count.
        let jsonl = [
            (900, true), (400, false), (100, false), (100, true), (1_200, false),
            (120, false), (500, true), (450, false), (1_000, false), (90, false)
        ].enumerated().map { index, item in
            let image = item.1 ? #","imagePath":"scan.png""# : ""
            return #"{"id":"item-\#(index)","text":"\#(item.0)"\#(image)}"#
        }.joined(separator: "\r\n")
        let backend = StubBatchBackend()

        let items = try await D3BatchClassifier.classify(
            try Self.parse(jsonl, ["--schema", "noul", "--jsonl", "-"]), relativeTo: directory.path
        ) { backend }

        #expect(items.map(\.id) == (0..<10).map { "item-\($0)" })
        #expect(items.map(\.bucket) == [
            "E1536", "E640", "E256", "E256", "E1536", "E256", "E640", "E640", "E1536", "E256"
        ])
        #expect(backend.preparations == ["900", "400", "100", "100", "1200", "120", "500", "450", "1000", "90"])
        #expect(backend.loads == [.e256, .e640, .e1536, .p320])
        #expect(backend.runs == ["100", "120", "90", "400", "450", "1200", "1000", "100", "500", "900"])
        #expect(try D3BatchClassifier.render(items).exitCode == 0)
    }

    @Test("S-02: an unreadable image and invalid lines carry inline errors, the rest answer, and the run exits 5")
    func partialFailureKeepsGoing() async throws {
        let jsonl = """
        {"id":"good","text":"100"}
        {"id":"missing","text":"100","imagePath":"absent.png"}
        {"id":"shape","text":"100","schema":"choice"}
        {"id":"empty"}
        {"id":"long","text":"2000"}
        {"text":"300","schema":"choice","options":["receipt","note"]}
        """
        let backend = StubBatchBackend()
        let items = try await D3BatchClassifier.classify(
            try Self.parse(jsonl, ["--schema", "noul", "--jsonl", "-"]),
            relativeTo: FileManager.default.temporaryDirectory.path
        ) { backend }

        #expect(items.map { $0.error?.code } == [
            nil, "image_unreadable", "invalid_classify_options", "invalid_classify_item", "input_too_long", nil
        ])
        #expect(items.last?.winner == "receipt")
        let page = try D3BatchClassifier.render(items)
        #expect(page.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let rendered = try #require(try JSONSerialization.jsonObject(with: page.stdout) as? [String: Any])
        #expect((rendered["results"] as? [[String: Any]])?.count == items.count)
    }

    @Test("A batch with no runnable line loads no model")
    func noRunnableLineLoadsNothing() async throws {
        let items = try await D3BatchClassifier.classify(
            try Self.parse(#"{"id":"a","text":"hi"}"#, ["--jsonl", "-"]), relativeTo: "/"
        ) {
            Issue.record("No model should load")
            return StubBatchBackend()
        }
        #expect(items.map { $0.error?.code } == ["invalid_classify_item"])
    }

    @Test("S-02: empty, non-object, and over-4 MiB input fail as a whole with usage_error")
    func wholeInputFailures() throws {
        for input in ["", "\n  \n", "[1]\n", "{\"text\":\"a\"}\nnope\n"] {
            let error = #expect(throws: SmithError.self) { try Self.parse(input, ["--jsonl", "-"]) }
            #expect(error?.code == "usage_error")
        }
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let big = directory.appendingPathComponent("big.jsonl")
        try Data(count: ClassifyBatchInput.maxBytes + 1).write(to: big)
        let error = #expect(throws: SmithError.self) { try ClassifyBatchInput.read(path: big.path) }
        #expect(error?.code == "usage_error")
    }

    private static func parse(_ jsonl: String, _ flags: [String]) throws -> [ClassifyBatchLine] {
        try ClassifyBatchInput.parse(Data(jsonl.utf8), defaults: try ClassifyContractOptions.parse(flags))
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-batch-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A classifier over a real `D3DynamicBucketRuntime` with stand-in buckets. A request's text is its prompt's
/// token count, and every image fits the smallest vision bucket.
private final class StubBatchBackend: D3BatchBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var prepLog: [String] = []
    private var loadLog: [D3BucketID] = []
    private var runLog: [String] = []
    private lazy var runtime = D3DynamicBucketRuntime(maxIdleBuckets: 3) { [unowned self] bucketID in
        lock.withLock { loadLog.append(bucketID) }
        return StubBucket(bucketID: bucketID)
    }

    var preparations: [String] { lock.withLock { prepLog } }
    var loads: [D3BucketID] { lock.withLock { loadLog } }
    var runs: [String] { lock.withLock { runLog } }

    func prepare(_ request: D3ClassifyRequest) async throws -> D3PreparedRequest {
        lock.withLock { prepLog.append(request.text) }
        let plan = D3BucketPlan(
            vision: request.imageURL == nil ? nil : .p320,
            text: try D3BucketID.textBucket(forTokens: Int(request.text) ?? 0)
        )
        let tokens = Array(repeating: 1, count: Int(request.text) ?? 0)
        return D3PreparedRequest(request: request, plan: plan, tokenIDs: tokens)
    }

    func classify(_ prepared: D3PreparedRequest) async throws -> ClassifyResult {
        let request = prepared.request
        lock.withLock { runLog.append(request.text) }
        if request.imageURL != nil { _ = try await runtime.bucket(.p320) }
        return try await runtime.classifyText(
            tokenCount: prepared.tokenIDs.count, kind: request.options.kind, optionKeys: request.options.optionKeys
        )
    }
}

private struct StubBucket: D3BucketInstance {
    let bucketID: D3BucketID

    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
        Dictionary(uniqueKeysWithValues: optionKeys.map { ($0, 1 / Double(optionKeys.count)) })
    }
}
