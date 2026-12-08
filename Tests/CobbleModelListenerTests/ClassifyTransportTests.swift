import Foundation
import SmithCore
@testable import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Warm classify transport and CLI dispatch")
struct ClassifyTransportTests {
    @Test("500 images travel in 32 ordered requests without sending paths")
    func imageCountLimit() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let dir = try Self.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = try #require(Data(base64Encoded: ClassifyListenerFixture.image))
        try png.write(to: dir.appendingPathComponent("dot.png"))
        let lines = try Self.lines(count: 500, path: "dot.png")
        let trace = RequestSizes()
        let session = URLSession(configuration: .ephemeral, delegate: trace, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let client = ModelListenerClient(baseURL: fixture.baseURL, session: session)

        let results = try await client.classify(lines, relativeTo: dir.path)
        #expect(results.map(\.id) == lines.map(\.id))
        #expect(results.allSatisfy { $0.winner == "no" })
        #expect(fixture.model.calls.value.count == 500)
        #expect(trace.sizes.value.count == 32)
        #expect(trace.sizes.value.allSatisfy { (1...(12 * 1_024 * 1_024)).contains($0) })
    }

    @Test("JSON overhead and base64 count toward 12 MiB, and an oversized individual image keeps its slot")
    func encodedByteLimit() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let dir = try Self.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let png = try #require(Data(base64Encoded: ClassifyListenerFixture.image))
        let paddedPNG = png + Data(count: 5 * 1_024 * 1_024)
        try paddedPNG.write(to: dir.appendingPathComponent("padded.png"))
        try Data(count: 9 * 1_024 * 1_024).write(to: dir.appendingPathComponent("large.png"))
        var lines = try Self.lines(count: 2, path: "padded.png")
        lines.insert(contentsOf: try Self.lines(count: 1, path: "large.png"), at: 1)
        let trace = RequestSizes()
        let session = URLSession(configuration: .ephemeral, delegate: trace, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let items = try await ModelListenerClient(baseURL: fixture.baseURL, session: session)
            .classify(lines, relativeTo: dir.path, offline: true)
        #expect(items.map { $0.error?.code } == [nil, "classify_item_too_large", nil])
        #expect(trace.sizes.value.count == 2)
        #expect(trace.sizes.value.allSatisfy { (6 * 1_024 * 1_024...12 * 1_024 * 1_024).contains($0) })
    }

    @Test("The CLI uses a verified listener for both modes, exits 5 for any bad line, and refuses a stale listener")
    func cliDispatch() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let dir = try Self.directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        var env = [ModelListenerEndpoint.baseURLOverrideVariable: fixture.baseURL.absoluteString]
        let single = ["classify", "--schema", "noul", "--text", "a ticket"]
        let good = try await TestCLI.runIsolated(cobble, single, home: dir.path, environment: env)
        #expect(good.exitCode == 0 && good.stdout.contains(#""bucket":"E256""#))
        let lines = """
        {"id":"a","text":"a map"}
        {"id":"b","imagePath":"missing.png"}
        {"id":"c","text":"a note"}
        """
        let file = dir.appendingPathComponent("batch.jsonl")
        try Data(lines.utf8).write(to: file)
        let batch = try await TestCLI.runIsolated(
            cobble, ["classify", "--offline", "--schema", "noul", "--jsonl", file.path],
            home: dir.path, environment: env
        )
        #expect(batch.exitCode == 5)
        let page = try JSONDecoder().decode([String: [ClassifyBatchResultItem]].self, from: Data(batch.stdout.utf8))
        #expect(page["results"]?.map(\.id) == ["a", "b", "c"])
        #expect(page["results"]?.map { $0.error?.code } == [nil, "image_unreadable", nil])
        env["COBBLE_BUILD_COMMIT"] = "different-test-build"
        let stale = try await TestCLI.runIsolated(cobble, single, home: dir.path, environment: env)
        #expect(stale.exitCode == 2 && stale.stdout.contains("ml_version_mismatch"))
        #expect(fixture.model.calls.value.count == 3)
    }

    private static func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("classify-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func lines(count: Int, path: String) throws -> [ClassifyBatchLine] {
        let options = try ClassifyOptionSet.parse(nil, kind: .noul)
        let item = ClassifyBatchItem(options: options, imagePath: path)
        return (0..<count).map { .init(id: "item-\($0)", item: .success(item)) }
    }
}

private final class RequestSizes: NSObject, URLSessionTaskDelegate {
    let sizes = SharedBox<[Int64]>([])

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        sizes.update { $0.append(task.countOfBytesSent) }
    }
}
