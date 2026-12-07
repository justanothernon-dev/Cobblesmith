import CobbleMLModels
import CobbleModelListener
import Darwin
import Foundation
import SmithCore
import Testing

@Suite("Model Listener routes")
struct ListenerRoutesTests {
    @Test("GET /health reports the build, the process, the idle countdown, and only models that are loaded")
    func healthReportsBuildProcessAndLoadedModels() async throws {
        let handle = try await ListenerHTTP.startListener()
        let cold = try await ListenerHTTP.send(port: handle.port, path: "/health").json()
        #expect(cold["status"] as? String == "ok")
        #expect(cold["version"] as? String == SmithCore.version)
        #expect(cold["commit"] as? String == SmithCore.buildCommit)
        #expect(cold["pid"] as? Int == Int(getpid()))
        #expect((cold["residentBytes"] as? Int ?? 0) > 0)
        #expect(cold["uptimeSeconds"] is Int)
        #expect((cold["traits"] as? [String])?.contains("Diarizer") == true)
        #expect((cold["compilingModels"] as? [String])?.isEmpty == true)
        #expect((cold["loadedModels"] as? [[String: Any]])?.isEmpty == true)
        let remaining = try #require(cold["idleSecondsRemaining"] as? Int)
        #expect((50...60).contains(remaining))

        _ = try await ListenerHTTP.send(port: handle.port, path: "/v1/embeddings", body: #"{"input":"hello"}"#)
        let warm = try await ListenerHTTP.send(port: handle.port, path: "/health").json()
        let loaded = try #require((warm["loadedModels"] as? [[String: Any]])?.first)
        #expect(loaded["id"] as? String == ModelManifest.embeddingGemma2TextModelID)
        #expect(loaded["computeUnits"] as? String == "cpuAndNeuralEngine")
        #expect(loaded["idleSeconds"] is Int)
        await handle.shutdown()
    }

    @Test("GET /v1/models lists every pinned model with its Hugging Face revision and what is cached")
    func modelsListsPinnedRevisionsAndCachedModels() async throws {
        let handle = try await ListenerHTTP.startListener(
            cachedModelIDs: { [ModelManifest.embeddingGemma2TextModelID, "parakeet-ultra"] }
        )
        let reply = try await ListenerHTTP.send(port: handle.port, path: "/v1/models").json()
        #expect(reply["object"] as? String == "list")
        let models = try #require(reply["data"] as? [[String: Any]])
        func model(_ id: String) throws -> [String: Any] {
            try #require(models.first { $0["id"] as? String == id }, "Missing \(id)")
        }
        for bundle in ModelManifest.allBundles {
            let entry = try model(bundle.id)
            #expect(entry["object"] as? String == "model")
            #expect(entry["owned_by"] as? String == bundle.repository)
            #expect(entry["revision"] as? String == bundle.revision)
        }
        #expect(try model(ModelManifest.embeddingGemma2TextModelID)["cached"] as? Bool == true)
        #expect(try model(ModelManifest.sigLIP2Base256.id)["cached"] as? Bool == false)
        let audio = try model("parakeet-ultra")
        #expect(audio["cached"] as? Bool == true)
        #expect(audio["revision"] == nil)
        await handle.shutdown()
    }

    @Test("POST /v1/embeddings takes a single string or the short model name and returns one item per text")
    func embeddingsAcceptsStringInputAndModelAlias() async throws {
        let received = SharedBox<[String]>([])
        let handle = try await ListenerHTTP.startListener(received: received)
        let single = try await ListenerHTTP.send(
            port: handle.port, path: "/v1/embeddings",
            body: #"{"input":"one","model":"embeddinggemma-2-coreml","encoding_format":"float"}"#
        )
        #expect(single.status == 200)
        #expect(single.headers["x-embedding-windowed"] == nil)
        let batch = try await ListenerHTTP.send(
            port: handle.port, path: "/v1/embeddings", body: #"{"input":["two","three"]}"#
        )
        #expect(received.value == ["one", "two", "three"])
        let json = try batch.json()
        #expect(json["object"] as? String == "list")
        let items = try #require(json["data"] as? [[String: Any]])
        #expect(items.map { $0["index"] as? Int } == [0, 1])
        #expect(items.allSatisfy { $0["object"] as? String == "embedding" })
        #expect(items.first?["embedding"] as? [Double] == [0.25, 0.5, 0.75])
        let usage = try #require(json["usage"] as? [String: Any])
        #expect(usage["prompt_tokens"] as? Int == 6)
        #expect(usage["total_tokens"] as? Int == 6)
        await handle.shutdown()
    }

    @Test("POST /v1/embeddings marks a windowed batch with X-Embedding-Windowed")
    func windowedBatchSetsHeader() async throws {
        let handle = try await ListenerHTTP.startListener(windowed: true)
        let reply = try await ListenerHTTP.send(port: handle.port, path: "/v1/embeddings", body: #"{"input":"long"}"#)
        #expect(reply.status == 200)
        #expect(reply.headers["x-embedding-windowed"] == "true")
        await handle.shutdown()
    }

    @Test("POST /v1/embeddings refuses malformed bodies, unknown models, and path-like fields without embedding")
    func embeddingsRefusesBadRequests() async throws {
        let received = SharedBox<[String]>([])
        let handle = try await ListenerHTTP.startListener(received: received)
        let refusedBodies = [
            "not json": "invalid_json",
            #"{"model":"x"}"#: "invalid_input",
            #"{"input":[]}"#: "invalid_input",
            #"{"input":[1,2]}"#: "invalid_input",
            #"{"input":"a","path":"/tmp/notes.txt"}"#: "unknown_field",
            #"{"input":"a","encoding_format":"base64"}"#: "unsupported_encoding_format",
            #"{"input":"a","model":"text-embedding-3-small"}"#: "model_not_found"
        ]
        for (body, code) in refusedBodies {
            let reply = try await ListenerHTTP.send(port: handle.port, path: "/v1/embeddings", body: body)
            #expect(reply.status == (code == "model_not_found" ? 404 : 400), "\(body)")
            let error = try #require(try reply.json()["error"] as? [String: Any])
            #expect(error["code"] as? String == code, "\(body)")
        }
        #expect(received.value.isEmpty)
        await handle.shutdown()
    }

    @Test("Host and Origin checks cover every path, including ones no route serves")
    func securityCoversEveryPath() async throws {
        let handle = try await ListenerHTTP.startListener()
        let origin = ["Origin": "https://browser.example"]
        #expect(try await ListenerHTTP.send(port: handle.port, path: "/health", headers: origin).status == 403)
        #expect(try await ListenerHTTP.send(port: handle.port, path: "/nowhere", headers: origin).status == 403)
        #expect(try await ListenerHTTP.send(port: handle.port, path: "/nowhere").status == 404)
        for host in ["localhost", "localhost:\(handle.port)", "127.0.0.1"] {
            let reply = try await ListenerHTTP.send(port: handle.port, path: "/health", headers: ["Host": host])
            #expect(reply.status == 200, "Host \(host)")
        }
        for host in ["127.0.0.1.remote.example", "0.0.0.0:\(handle.port)", "localhost:abc"] {
            let reply = try await ListenerHTTP.send(port: handle.port, path: "/health", headers: ["Host": host])
            #expect(reply.status == 403, "Host \(host)")
        }
        await handle.shutdown()
    }

    @Test("A status probe does not postpone the idle exit")
    func healthProbesDoNotKeepTheListenerAlive() async throws {
        let handle = try await ListenerHTTP.startListener(configuration: .init(idleTimeout: .milliseconds(600)))
        let started = ContinuousClock.now
        let probing = Task {
            while !Task.isCancelled {
                _ = try? await ListenerHTTP.send(port: handle.port, path: "/health")
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        try await handle.waitUntilExit()
        probing.cancel()
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    @Test("A socket bound to every interface is refused, and so is a port outside the valid range")
    func nonLoopbackSocketsAreRefused() async throws {
        let server = ModelListenerServer(embeddings: TextEmbeddingService {
            StubEmbeddingBackend(received: .init([]))
        })
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        try #require(bound == 0)
        await #expect { try await server.start(boundSocketFD: descriptor) } throws: { error in
            (error as? SmithError)?.code == "listener_not_loopback"
        }
        await #expect { try await server.start(port: 70_000) } throws: { error in
            (error as? SmithError)?.code == "invalid_port"
        }
    }

    @Test("A request that finds the model uncompiled starts one background load and is told to retry")
    func coldCompileStartsOneBackgroundLoad() async throws {
        let loads = SharedBox<Int>(0)
        let received = SharedBox<[String]>([])
        let release = AsyncStream<Void>.makeStream()
        let service = TextEmbeddingService {
            loads.update { $0 += 1 }
            for await _ in release.stream { break }
            return StubEmbeddingBackend(received: received)
        }
        let compiledOnDisk = SharedBox<Bool>(false)
        let gate = EmbeddingsColdCompile(service: service) { compiledOnDisk.value }
        #expect(await gate.isCompiling())
        #expect(await gate.isCompiling())
        release.continuation.yield()
        while await !service.isLoaded { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await !gate.isCompiling())
        #expect(loads.value == 1)
        #expect(received.value.isEmpty)

        // A model that is already compiled loads inside the request, with no retry asked of the client.
        let compiled = EmbeddingsColdCompile(
            service: TextEmbeddingService { StubEmbeddingBackend(received: .init([])) }
        ) { true }
        #expect(await !compiled.isCompiling())
    }
}
