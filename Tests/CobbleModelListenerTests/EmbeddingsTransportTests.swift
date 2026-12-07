import CobbleMLModels
import CobbleModelListener
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Embeddings transport: Model Listener first, one-shot cobble-ml otherwise")
struct EmbeddingsTransportTests {
    private static let modelID = ModelManifest.embeddingGemma2TextModelID
    private static let fallbackBatch = EmbeddedTextBatch(modelID: "one-shot", vectors: [[1]], promptTokens: 1)

    private static func transport(
        listenerPort: Int?, commit: String = SmithCore.buildCommit, subprocessCalls: SharedBox<[Bool]>
    ) -> EmbeddingsTransport {
        EmbeddingsTransport(
            listenerBaseURL: listenerPort.flatMap { URL(string: "http://127.0.0.1:\($0)") },
            expectedCommit: commit,
            embeddingModelID: modelID
        ) { _, offline in
            subprocessCalls.update { $0.append(offline) }
            return fallbackBatch
        }
    }

    @Test("An installed listener serves the texts unchanged and no cobble-ml process starts")
    func listenerServesWhenInstalled() async throws {
        let received = SharedBox<[String]>([])
        let handle = try await ListenerHTTP.startListener(received: received, windowed: true)
        let subprocessCalls = SharedBox<[Bool]>([])
        let texts = ["task: search result | query: dentist receipt", "--offline"]

        let batch = try await Self.transport(listenerPort: handle.port, subprocessCalls: subprocessCalls)
            .embed(texts: texts)
        #expect(received.value == texts)
        #expect(batch.modelID == Self.modelID)
        #expect(batch.vectors == [[0.25, 0.5, 0.75], [0.25, 0.5, 0.75]])
        #expect(batch.promptTokens == 6)
        #expect(batch.windowed)
        #expect(subprocessCalls.value.isEmpty)
        await handle.shutdown()
    }

    @Test("Without a listener, or with one that cannot be reached, the one-shot cobble-ml path runs")
    func subprocessFallback() async throws {
        let subprocessCalls = SharedBox<[Bool]>([])
        let notInstalled = try await Self.transport(listenerPort: nil, subprocessCalls: subprocessCalls)
            .embed(texts: ["a"], offline: true)
        #expect(notInstalled == Self.fallbackBatch)

        let handle = try await ListenerHTTP.startListener()
        let closedPort = handle.port
        await handle.shutdown()
        let unreachable = try await Self.transport(listenerPort: closedPort, subprocessCalls: subprocessCalls)
            .embed(texts: ["a"])
        #expect(unreachable == Self.fallbackBatch)
        #expect(subprocessCalls.value == [true, false])
    }

    @Test("A listener built from another commit is refused with ml_version_mismatch")
    func commitMismatchIsRefused() async throws {
        let received = SharedBox<[String]>([])
        let handle = try await ListenerHTTP.startListener(received: received)
        let subprocessCalls = SharedBox<[Bool]>([])
        await #expect {
            try await Self.transport(listenerPort: handle.port, commit: "0ther", subprocessCalls: subprocessCalls)
                .embed(texts: ["a"])
        } throws: { error in
            let failure = error as? SmithError
            return failure?.code == "ml_version_mismatch" && failure?.exitCode == .usageError
        }
        #expect(received.value.isEmpty && subprocessCalls.value.isEmpty)
        await handle.shutdown()
    }

    @Test("An offline request uses the listener only when its model is already cached")
    func offlineNeverTriggersAListenerDownload() async throws {
        let received = SharedBox<[String]>([])
        let cached = SharedBox<[String]>([])
        let handle = try await ListenerHTTP.startListener(received: received, cachedModelIDs: { cached.value })
        let subprocessCalls = SharedBox<[Bool]>([])
        let transport = Self.transport(listenerPort: handle.port, subprocessCalls: subprocessCalls)

        #expect(try await transport.embed(texts: ["a"], offline: true) == Self.fallbackBatch)
        #expect(received.value.isEmpty)
        cached.update { $0 = [Self.modelID] }
        #expect(try await transport.embed(texts: ["a"], offline: true).modelID == Self.modelID)
        #expect(received.value == ["a"])
        #expect(subprocessCalls.value == [true])
        await handle.shutdown()
    }

    @Test("A 503 while the model compiles is retried after the Retry-After the listener names")
    func compilingListenerIsRetried() async throws {
        let compiling = SharedBox(true)
        let handle = try await ListenerHTTP.startListener(
            configuration: .init(idleTimeout: .seconds(60), retryAfterSeconds: 7),
            isCompiling: { compiling.value }
        )
        let pauses = SharedBox<[Duration]>([])
        let client = ModelListenerClient(baseURL: try #require(URL(string: "http://127.0.0.1:\(handle.port)")))
        let batch = try await client.embed(texts: ["a"]) { pause in
            pauses.update { $0.append(pause) }
            if pauses.value.count == 2 { compiling.update { $0 = false } }
        }
        #expect(batch.vectors.count == 1)
        #expect(pauses.value == [.seconds(7), .seconds(7)])

        compiling.update { $0 = true }
        await #expect { try await client.embed(texts: ["a"], patience: .seconds(10)) { _ in } } throws: { error in
            let failure = error as? SmithError
            return failure?.code == "model_compiling" && failure?.retrySafe == true
        }
        await handle.shutdown()
    }

    @Test("The listener address is the override, then the standard port once the job file is installed")
    func endpointResolution() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-endpoint-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(ModelListenerEndpoint.resolve(home: home, environment: [:]) == nil)
        let override = [ModelListenerEndpoint.baseURLOverrideVariable: "http://127.0.0.1:31999"]
        #expect(ModelListenerEndpoint.resolve(home: home, environment: override)?.port == 31_999)
        let remote = [ModelListenerEndpoint.baseURLOverrideVariable: "http://remote.example:30000"]
        #expect(ModelListenerEndpoint.resolve(home: home, environment: remote) == nil)

        let plist = MLRuntimePaths.listenerPlistURL(home: home)
        try FileManager.default.createDirectory(
            at: plist.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data().write(to: plist)
        let installed = ModelListenerEndpoint.resolve(home: home, environment: [:])
        #expect(installed?.absoluteString == "http://127.0.0.1:30000")
    }

    @Test("cobble-ml serve --port answers on loopback and exits 0 once idle")
    func serveExitsZeroWhenIdle() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let runtime = cobble.deletingLastPathComponent().appendingPathComponent(MLRuntimePaths.executableName)
        try #require(FileManager.default.isExecutableFile(atPath: runtime.path), "cobble-ml is not built")
        let probe = try await ListenerHTTP.startListener()
        let port = probe.port
        await probe.shutdown()

        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-serve-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let serving = Task {
            try await TestCLI.runIsolated(
                runtime, ["serve", "--port", "\(port)", "--idle-timeout", "2s"], home: home.path
            )
        }
        var health: [String: Any]?
        for _ in 0..<100 where health == nil {
            try await Task.sleep(for: .milliseconds(50))
            health = try? await ListenerHTTP.send(port: port, path: "/health").json()
        }
        #expect(health?["status"] as? String == "ok")
        #expect(health?["commit"] as? String == SmithCore.buildCommit)
        let output = try await serving.value
        #expect(output.exitCode == 0)
        #expect(output.stdout.isEmpty && output.stderr.isEmpty)

        let conflicting = try await TestCLI.runIsolated(runtime, ["serve"], home: home.path)
        #expect(conflicting.exitCode == SmithExitCode.usageError.rawValue)
    }
}
