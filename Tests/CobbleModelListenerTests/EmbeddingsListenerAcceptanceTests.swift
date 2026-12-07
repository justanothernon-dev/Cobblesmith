import CobbleMLModels
import CobbleModelListener
import Darwin
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Socket-Activated Model Listener, Embeddings Contract, and Passive Doctor Probe")
struct EmbeddingsListenerAcceptanceTests {
    @Test("S-04: Pre-bound socket listener rejects non-loopback Host, Origin, and file paths, and exits on idle")
    func preBoundSocketEnforcesSecurityAndExitsOnIdle() async throws {
        let (socketFD, port) = try Self.makeBoundLoopbackSocket()
        let service = Self.makeRecordingEmbeddingService(recordedInputs: ListenerBox([]))
        let server = ModelListenerServer(
            embeddings: service,
            configuration: ModelListenerConfiguration(idleTimeout: .milliseconds(300), retryAfterSeconds: 30),
            cachedModelIDs: { [ModelManifest.embeddingGemma2TextModelID] }
        )
        let handle = try await server.start(boundSocketFD: socketFD)

        let badHostStatus = try await Self.postEmbeddingsRaw(
            port: port,
            headers: ["Host": "remote.example:30000"],
            body: "{\"input\":[\"hi\"],\"model\":\"\(ModelManifest.embeddingGemma2TextModelID)\"}"
        ).statusCode
        #expect(badHostStatus == 403)

        let originStatus = try await Self.postEmbeddingsRaw(
            port: port,
            headers: ["Origin": "https://browser.example"],
            body: "{\"input\":[\"hi\"],\"model\":\"\(ModelManifest.embeddingGemma2TextModelID)\"}"
        ).statusCode
        #expect(originStatus == 403)

        let pathPayloadStatus = try await Self.postEmbeddingsRaw(
            port: port,
            headers: [:],
            body: "{\"file\":\"/tmp/secret.txt\",\"input\":[\"hi\"],\"model\":\"embeddinggemma-2-coreml-70fcf18f\"}"
        ).statusCode
        #expect(pathPayloadStatus == 400 || pathPayloadStatus == 422)

        try await handle.waitUntilExit()
    }

    @Test("S-05: /v1/embeddings passes raw pre-prefixed text unmodified and returns 503 Retry-After while compiling")
    func embeddingsPassesPrePrefixedStringsUnmodifiedAndHandlesColdCompile() async throws {
        let recorded = ListenerBox<[String]>([])
        let compiling = ListenerBox(true)
        let service = Self.makeRecordingEmbeddingService(recordedInputs: recorded)
        let server = ModelListenerServer(
            embeddings: service,
            configuration: ModelListenerConfiguration(idleTimeout: .seconds(30), retryAfterSeconds: 30),
            isCompilingEmbeddings: { compiling.value },
            cachedModelIDs: { [ModelManifest.embeddingGemma2TextModelID] }
        )
        let handle = try await server.start(port: 0)
        defer { Task { await handle.shutdown() } }

        let compilingReply = try await Self.postEmbeddingsRaw(
            port: handle.port,
            headers: [:],
            body: "{\"input\":[\"warmup\"],\"model\":\"\(ModelManifest.embeddingGemma2TextModelID)\"}"
        )
        #expect(compilingReply.statusCode == 503)
        #expect(compilingReply.retryAfter == "30")

        compiling.value = false
        let prefixed = "task: search result | query: dentist receipt"
        let okReply = try await Self.postEmbeddingsRaw(
            port: handle.port,
            headers: [:],
            body: "{\"input\":[\"\(prefixed)\"],\"model\":\"\(ModelManifest.embeddingGemma2TextModelID)\"}"
        )
        #expect(okReply.statusCode == 200)
        #expect(recorded.value == [prefixed])

        let json = try #require(try JSONSerialization.jsonObject(with: okReply.body) as? [String: Any])
        #expect(json["model"] as? String == ModelManifest.embeddingGemma2TextModelID)
        let dataItems = try #require(json["data"] as? [[String: Any]])
        let vector = try #require(dataItems.first?["embedding"] as? [Double])
        #expect(vector.count == 768)
        let usage = try #require(json["usage"] as? [String: Any])
        #expect((usage["prompt_tokens"] as? Int ?? 0) > 0)
    }

    @Test("S-15b: Passive doctor probe checks launchctl print first and never wakes a dormant socket")
    func passiveDoctorProbeNeverWakesDormantSocket() async throws {
        let healthCalls = ListenerBox(0)
        let dormantOutput = """
        gui/501/dev.cobblesmith.model-listener = {
            active count = 0
            state = waiting
        }
        """
        let dormant = await DoctorMLReport.inspectLiveListener(
            plistInstalled: true,
            runLaunchctlPrint: { (0, dormantOutput) },
            fetchHealth: {
                healthCalls.withLock { $0 += 1 }
                return .object(["status": .string("ok")])
            }
        )
        #expect(dormant.plistInstalled == true)
        #expect(dormant.running == false)
        #expect(dormant.pid == nil)
        #expect(healthCalls.value == 0)

        let activeOutput = """
        gui/501/dev.cobblesmith.model-listener = {
            active count = 1
            state = running
            pid = 48210
        }
        """
        let active = await DoctorMLReport.inspectLiveListener(
            plistInstalled: true,
            runLaunchctlPrint: { (0, activeOutput) },
            fetchHealth: {
                healthCalls.withLock { $0 += 1 }
                return .object(["status": .string("ok")])
            }
        )
        #expect(active.plistInstalled == true)
        #expect(active.running == true)
        #expect(active.pid == 48_210)
        #expect(active.health != nil)
        #expect(healthCalls.value == 1)
    }

    private struct RawHTTPReply {
        let statusCode: Int
        let retryAfter: String?
        let body: Data
    }

    private static func makeRecordingEmbeddingService(recordedInputs: ListenerBox<[String]>) -> TextEmbeddingService {
        TextEmbeddingService {
            RecordingEmbedBackend(modelID: ModelManifest.embeddingGemma2TextModelID) { texts in
                recordedInputs.withLock { $0.append(contentsOf: texts) }
                let vectors = texts.map { _ -> [Float] in
                    var vec = [Float](repeating: 0, count: 768)
                    vec[0] = 1.0
                    return vec
                }
                return EmbeddedTextBatch(
                    modelID: ModelManifest.embeddingGemma2TextModelID,
                    vectors: vectors,
                    promptTokens: texts.count * 6
                )
            }
        }
    }

    private static func postEmbeddingsRaw(
        port: Int,
        headers: [String: String],
        body: String
    ) async throws -> RawHTTPReply {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/embeddings"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = Data(body.utf8)
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        let (data, response) = try await session.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        return RawHTTPReply(
            statusCode: http.statusCode,
            retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
            body: data
        )
    }

    private static func makeBoundLoopbackSocket() throws -> (fd: Int32, port: Int) {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else {
            throw SmithError(code: "socket_failed", message: "Could not open TCP test socket.")
        }
        var reuse: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(sock, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(sock, 16) == 0 else {
            Darwin.close(sock)
            throw SmithError(code: "bind_failed", message: "Could not bind loopback test socket.")
        }
        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(sock, saPtr, &len)
            }
        }
        return (sock, Int(UInt16(bigEndian: boundAddr.sin_port)))
    }
}

private struct RecordingEmbedBackend: TextEmbeddingBackend {
    let modelID: String
    let run: @Sendable ([String]) async throws -> EmbeddedTextBatch

    func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        try await run(texts)
    }
}

private final class ListenerBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        storage = initial
    }

    var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.withLock { body(&storage) }
    }
}
