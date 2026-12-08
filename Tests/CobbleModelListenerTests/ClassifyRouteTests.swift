import CobbleMLModels
import CobbleModelListener
import CoreGraphics
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Warm classification over loopback HTTP")
struct ClassifyRouteTests {
    @Test("Rejects path fields, foreign Host and browser Origin before running a model")
    func refusesPathsAndRemoteRequests() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let path = #"{"schema":"noul","imagePath":"invented.png"}"#
        let nestedPath = #"{"schema":"noul","items":[{"text":"first"},{"path":"invented.png"}]}"#
        for body in [path, nestedPath] {
            let reply = try await fixture.post(body)
            #expect(reply.status == 400)
            #expect(try (reply.json()["error"] as? [String: Any])?["code"] as? String == "unknown_field")
        }
        for headers in [["Host": "remote.example"], ["Origin": "https://browser.example"]] {
            #expect(try await fixture.post(path, headers: headers).status == 403)
        }
        #expect(fixture.model.calls.value.isEmpty)
        #expect(fixture.loads.value == 0)
    }

    @Test("Single and batch calls share one classifier, apply defaults, and decode images in memory")
    func servesImagesAndText() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let single = try await fixture.post(#"{"schema":"choice","options":["map","ticket"],"text":"a map"}"#)
        #expect(single.status == 200)
        let items = """
        {"schema":"choice","question":"Which one?","options":["map","ticket"],"offline":true,"items":[
          {"id":"picture","imageBase64":"\(ClassifyListenerFixture.image)"},
          {"id":"bad","imageBase64":"!"},
          {"id":"words","schema":"noul","question":"Paper?","text":"ticket"}
        ]}
        """
        let batch = try await fixture.post(items)
        let records = try #require(try batch.json()["results"] as? [[String: Any]])
        #expect(records.map { $0["id"] as? String } == ["picture", "bad", "words"])
        #expect(records.map { $0["winner"] as? String } == ["map", nil, "no"])
        #expect((records[1]["error"] as? [String: Any])?["code"] as? String == "image_unreadable")
        let calls = fixture.model.calls.value
        #expect(calls.map(\.question) == [nil, "Paper?", "Which one?"])
        #expect(calls.map(\.width) == [nil, nil, 1])
        #expect(calls.map(\.offline) == [false, true, true])
        #expect(fixture.loads.value == 1)
    }

    @Test("A shared model load failure fails the whole batch once and the next request retries")
    func failedModelLoad() async throws {
        let attempts = SharedBox(0)
        let model = RecordingClassifier(clock: SharedBox(.now))
        let embeddings = TextEmbeddingService { StubEmbeddingBackend(received: SharedBox([])) }
        let handle = try await ModelListenerServer(embeddings: embeddings, loadClassifier: {
            attempts.update { $0 += 1 }
            if attempts.value == 1 { throw SmithError(code: "model_not_cached", message: "Model unavailable.") }
            return model
        }).start(port: 0)
        defer { Task { await handle.shutdown() } }
        let batch = #"{"schema":"noul","items":[{"text":"one"},{"text":"two"}]}"#
        let failure = try await ListenerHTTP.send(port: handle.port, path: "/v1/classify", body: batch)
        #expect(failure.status == 500)
        #expect(try (failure.json()["error"] as? [String: Any])?["code"] as? String == "model_not_cached")
        #expect(attempts.value == 1 && model.calls.value.isEmpty)
        let next = try await ListenerHTTP.send(port: handle.port, path: "/v1/classify", body: batch)
        #expect(next.status == 200 && attempts.value == 2 && model.calls.value.count == 2)
    }

    @Test("Classify limits both declared and chunked bodies to 16 MiB")
    func bodyLimit() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        let url = fixture.baseURL.appendingPathComponent("v1/classify")
        let limit = 16 * 1_024 * 1_024
        for stream in [false, true] {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            let data = Data(repeating: 32, count: limit + 1)
            if stream { request.httpBodyStream = InputStream(data: data) } else { request.httpBody = data }
            let (body, reply) = try await URLSession.shared.data(for: request)
            #expect((reply as? HTTPURLResponse)?.statusCode == 413)
            #expect(String(bytes: body, encoding: .utf8)?.contains("payload_too_large") == true)
        }
        let json = #"{"schema":"noul","text":"at the limit"}"#
        let exact = json + String(repeating: " ", count: limit - json.utf8.count)
        #expect(try await fixture.post(exact).status == 200)
        #expect(fixture.model.calls.value.count == 1)
    }

    @Test("Health tracks each bucket's idle time and the periodic tick expires it without another classification")
    func periodicEvictionKeepsListenerHealthy() async throws {
        let fixture = try await ClassifyListenerFixture.start()
        defer { Task { await fixture.handle.shutdown() } }
        func models() async throws -> [[String: Any]] {
            let reply = try await ListenerHTTP.send(port: fixture.handle.port, path: "/health").json()
            #expect(reply["status"] as? String == "ok")
            return try #require(reply["loadedModels"] as? [[String: Any]])
        }
        _ = try await fixture.post(#"{"schema":"noul","imageBase64":"\#(ClassifyListenerFixture.image)"}"#)
        fixture.clock.update { $0 += .seconds(15) }
        let warm = try await models()
        #expect(warm.compactMap { $0["id"] as? String } == ["E256", "P320"])
        #expect(warm.allSatisfy { $0["computeUnits"] as? String == "cpuAndGPU" && $0["idleSeconds"] as? Int == 15 })
        _ = try await ListenerHTTP.send(port: fixture.handle.port, path: "/v1/embeddings", body: #"{"input":"map"}"#)
        fixture.clock.update { $0 += .seconds(285) }
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await fixture.model.bucketIdleTimes.isEmpty), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await models().compactMap { $0["id"] as? String } == [ModelManifest.embeddingGemma2TextModelID])
    }
}

struct ClassifyListenerFixture {
    // One invented 1x1 PNG.
    static let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/il8AAAAASUVORK5CYII="
    let handle: ModelListenerHandle
    let baseURL: URL
    let model: RecordingClassifier
    let clock: SharedBox<ContinuousClock.Instant>
    let loads: SharedBox<Int>

    static func start() async throws -> Self {
        let clock = SharedBox(ContinuousClock.now)
        let model = RecordingClassifier(clock: clock)
        let loads = SharedBox(0)
        let service = TextEmbeddingService { StubEmbeddingBackend(received: SharedBox([])) }
        let server = ModelListenerServer(
            embeddings: service, evictionInterval: .milliseconds(25),
            loadClassifier: {
                loads.update { $0 += 1 }
                return model
            }
        )
        let handle = try await server.start(port: 0)
        let url = try #require(URL(string: "http://127.0.0.1:\(handle.port)"))
        return Self(handle: handle, baseURL: url, model: model, clock: clock, loads: loads)
    }

    func post(_ body: String, headers: [String: String] = [:]) async throws -> ListenerReplyForTest {
        try await ListenerHTTP.send(port: handle.port, path: "/v1/classify", body: body, headers: headers)
    }
}

struct RecordingClassifier: WarmD3Classifying {
    struct Call: Sendable {
        let question: String?
        let width: Int?
        let offline: Bool
    }

    let calls = SharedBox<[Call]>([])
    let runtime: D3DynamicBucketRuntime

    init(clock: SharedBox<ContinuousClock.Instant>) {
        runtime = D3DynamicBucketRuntime(now: { clock.value }, loadBucket: { TestBucket(bucketID: $0) })
    }

    var bucketIdleTimes: [D3BucketID: Duration] { get async { await runtime.bucketIdleTimes } }

    func evictExpiredBuckets() async { await runtime.evictExpiredBuckets() }

    func classify(_ request: D3ClassifyRequest, image: CGImage?) async throws -> ClassifyResult {
        #expect(request.imageURL == nil)
        let call = Call(question: request.question, width: image?.width, offline: D3MiniClassifier.requestIsOffline)
        calls.update { $0.append(call) }
        if image != nil { _ = try await runtime.bucket(.p320) }
        return try await runtime.classifyText(
            tokenCount: 30, kind: request.options.kind, optionKeys: request.options.optionKeys
        )
    }

    private struct TestBucket: D3BucketInstance {
        let bucketID: D3BucketID

        func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double] {
            [try #require(optionKeys.first): 1]
        }
    }
}
