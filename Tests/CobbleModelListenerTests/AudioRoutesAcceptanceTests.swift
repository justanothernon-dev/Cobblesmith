import CobbleAudioRuntime
import CobbleMLModels
import CobbleModelListener
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Model Listener Audio Endpoints and Speak CLI Contract")
struct AudioRoutesAcceptanceTests {
    @Test("S-07: /v1/audio/speech and /v1/audio/transcriptions reject foreign Origin/Host, mp3, and >100 MB body")
    func audioEndpointsEnforceSecurityFormatsAndBodyCap() async throws {
        let server = Self.makeTestServer()
        let handle = try await server.start(port: 0)
        defer { Task { await handle.shutdown() } }

        let originSpeech = try await Self.postJSON(
            port: handle.port,
            path: "/v1/audio/speech",
            headers: ["Origin": "https://evil.example"],
            body: "{\"input\":\"hello\",\"model\":\"phonon31m\"}"
        )
        #expect(originSpeech.statusCode == 403)

        let badHostTx = try await Self.postMultipart(
            port: handle.port,
            headers: ["Host": "remote.example:30000"],
            audioBytes: Data("RIFF".utf8)
        )
        #expect(badHostTx.statusCode == 403)

        let mp3Reply = try await Self.postJSON(
            port: handle.port,
            path: "/v1/audio/speech",
            headers: [:],
            body: "{\"input\":\"hello\",\"model\":\"phonon31m\",\"response_format\":\"mp3\"}"
        )
        #expect(mp3Reply.statusCode == 400)

        let oversizedStatus = try await Self.postOversizedContentLength(port: handle.port)
        #expect(oversizedStatus == 413)
    }

    @Test("S-07: /v1/audio/speech returns WAV and Opus-in-CAF and /v1/audio/transcriptions transcribes multipart")
    func audioEndpointsServeWavCafAndMultipartTranscription() async throws {
        let server = Self.makeTestServer()
        let handle = try await server.start(port: 0)
        defer { Task { await handle.shutdown() } }

        let wavReply = try await Self.postJSON(
            port: handle.port,
            path: "/v1/audio/speech",
            headers: [:],
            body: "{\"input\":\"hello\",\"model\":\"phonon31m\",\"response_format\":\"wav\"}"
        )
        #expect(wavReply.statusCode == 200)
        #expect(wavReply.body.prefix(4) == Data("RIFF".utf8))

        let cafReply = try await Self.postJSON(
            port: handle.port,
            path: "/v1/audio/speech",
            headers: [:],
            body: "{\"input\":\"hello\",\"model\":\"phonon31m\",\"response_format\":\"caf\"}"
        )
        #expect(cafReply.statusCode == 200)
        #expect(cafReply.body.prefix(4) == Data("caff".utf8))

        let txReply = try await Self.postMultipart(
            port: handle.port,
            headers: [:],
            audioBytes: Data("RIFF-stub-bytes".utf8)
        )
        #expect(txReply.statusCode == 200)
        let txJSON = try #require(try JSONSerialization.jsonObject(with: txReply.body) as? [String: Any])
        #expect(txJSON["text"] as? String == "spoken note")
    }

    private static func makeTestServer() -> ModelListenerServer {
        let embedService = TextEmbeddingService {
            StubEmbedBackend(modelID: ModelManifest.embeddingGemma2TextModelID)
        }
        let pcm = SynthesizedPCM(samples: [Float](repeating: 0.1, count: 2_400), sampleRate: 24_000)
        return ModelListenerServer(
            embeddings: embedService,
            configuration: ModelListenerConfiguration(idleTimeout: .seconds(30)),
            speechHandler: { input in
                try AudioFormatEncoder.encode(pcm, format: input.responseFormat ?? "wav")
            },
            transcribeHandler: { input in
                Data("{\"language\":\"\(input.language ?? "en")\",\"text\":\"spoken note\"}".utf8)
            }
        )
    }

    @Test("S-02b: cobble schema speak works unconditionally and absent MLAudioTTS returns capability_not_built")
    func schemaSpeakWorksAndAbsentTraitReturnsCapabilityNotBuilt() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let schemaRun = try await TestProcess.run(
            executable: cobbleBinary,
            arguments: ["schema", "speak"],
            standardInput: .nullDevice
        )
        #expect(schemaRun.exitCode == 0)

        let receipt = SpeakReceipt(
            path: "/tmp/reply.wav",
            format: "wav",
            model: "phonon31m",
            voice: "default",
            durationSeconds: 1.25,
            bytes: 60_044
        )
        let rendered = try #require(
            String(data: try SmithRenderer.renderList(SmithPage(results: [receipt])).stdout, encoding: .utf8)
        )
        let violations = try await JSONSchemaChecker.violations(response: rendered, command: ["speak"])
        #expect(violations.isEmpty, "Schema violations: \(violations)")

        #if !MLAudioTTS
        let cobbleML = try await Self.buildDefaultCobbleML()
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s02b-\(UUID().uuidString.prefix(8)).wav")
        defer { try? FileManager.default.removeItem(at: outURL) }
        let speakRun = try await TestProcess.run(
            executable: cobbleML,
            arguments: ["speak", "--out", outURL.path, "hi"],
            standardInput: .nullDevice
        )
        #expect(speakRun.exitCode == SmithExitCode.usageError.rawValue)
        let errorObj = try #require(
            (try JSONSerialization.jsonObject(with: Data(speakRun.stdout.utf8)) as? [String: Any])?["error"]
                as? [String: Any]
        )
        #expect(errorObj["code"] as? String == "capability_not_built")
        let combined = [
            errorObj["message"] as? String,
            errorObj["remediation"] as? String,
            errorObj["hint"] as? String
        ].compactMap { $0 }.joined(separator: " ")
        #expect(combined.contains("MLAudioTTS"))
        #endif
    }

    private struct Reply {
        let statusCode: Int
        let body: Data
    }

    private static func postJSON(
        port: Int,
        path: String,
        headers: [String: String],
        body: String
    ) async throws -> Reply {
        let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = Data(body.utf8)
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return Reply(statusCode: try #require(response as? HTTPURLResponse).statusCode, body: data)
    }

    private static func postMultipart(port: Int, headers: [String: String], audioBytes: Data) async throws -> Reply {
        let boundary = "Boundary-\(UUID().uuidString)"
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/audio/transcriptions"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        var body = Data()
        body.append(contentsOf: "--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"file\"; filename=\"clip.wav\"\r\n".utf8)
        body.append(contentsOf: "Content-Type: audio/wav\r\n\r\n".utf8)
        body.append(audioBytes)
        body.append(contentsOf: "\r\n--\(boundary)\r\n".utf8)
        body.append(contentsOf: "Content-Disposition: form-data; name=\"language\"\r\n\r\nen\r\n".utf8)
        body.append(contentsOf: "--\(boundary)--\r\n".utf8)
        request.httpBody = body
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return Reply(statusCode: try #require(response as? HTTPURLResponse).statusCode, body: data)
    }

    private static func postOversizedContentLength(port: Int) async throws -> Int {
        let rawRequest = [
            "POST /v1/audio/transcriptions HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Content-Type: multipart/form-data; boundary=Oversized",
            "Content-Length: 104857601",
            "Connection: close",
            "",
            "--Oversized"
        ].joined(separator: "\r\n")
        return try Self.sendRawHTTPAndReadStatus(port: port, payload: Data(rawRequest.utf8))
    }

    private static func sendRawHTTPAndReadStatus(port: Int, payload: Data) throws -> Int {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw SmithError(code: "socket_failed", message: "socket failed") }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { throw SmithError(code: "connect_failed", message: "connect failed") }
        _ = payload.withUnsafeBytes { send(sock, $0.baseAddress, payload.count, 0) }
        var buffer = [UInt8](repeating: 0, count: 512)
        let received = recv(sock, &buffer, buffer.count, 0)
        guard received > 0, let head = String(bytes: buffer.prefix(received), encoding: .utf8) else { return 0 }
        let statusToken = head.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first
        return statusToken.flatMap { Int($0) } ?? 0
    }

    private static func buildDefaultCobbleML() async throws -> URL {
        let candidates = [".build/debug/cobble-ml", ".build/arm64-apple-macosx/debug/cobble-ml"]
        for path in candidates {
            let url = TestCLI.repoRoot.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble-ml"],
            workingDirectory: TestCLI.repoRoot,
            timeout: .seconds(600)
        )
        for path in candidates {
            let url = TestCLI.repoRoot.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw SmithError(code: "binary_not_found", message: "Built cobble-ml not found")
    }
}

private struct StubEmbedBackend: TextEmbeddingBackend {
    let modelID: String

    func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        EmbeddedTextBatch(
            modelID: modelID,
            vectors: texts.map { _ in [Float](repeating: 0, count: 768) },
            promptTokens: texts.count
        )
    }
}
