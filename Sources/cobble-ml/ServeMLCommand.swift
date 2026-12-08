import ArgumentParser
import CobbleAudioRuntime
import CobbleMLModels
import CobbleModelListener
import os
import SmithCore
import SmithMLContract

/// Runs the Model Listener until it has been idle for its timeout, then exits `0` so no process holds
/// model memory between bursts of requests.
struct ServeML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Serve classification, embeddings, speech, and transcription over loopback HTTP until idle.",
        discussion: """
        launchd runs this with --socket-activated when a client connects to 127.0.0.1:30000. \
        Use --port to run a listener by hand; it binds 127.0.0.1 only.
        """
    )

    @Flag(help: "Serve the socket launchd hands over. Only the installed launchd job can use this.")
    var socketActivated = false

    @Option(help: "Bind 127.0.0.1 on this port instead of taking a socket from launchd.")
    var port: Int?

    @Option(help: "Exit after this long without a request, such as 30s or 15m. Defaults to ml.listenerIdleTimeout.")
    var idleTimeout: String?

    func validate() throws {
        guard socketActivated != (port != nil) else {
            throw ValidationError("Pass exactly one of --socket-activated or --port <N>.")
        }
    }

    func rendered() async throws -> PermissionHostOneShotResult {
        let config = try SmithConfigLoader.load()
        let timeout = try ModelListenerEndpoint.idleTimeout(flag: idleTimeout, config: config)
        let bucketTimeout = try D3DynamicBucketRuntime.idleTimeout(configuredIn: config)
        let bucketLimit = try D3DynamicBucketRuntime.maxIdleBuckets(configuredIn: config)
        let cache = ModelCacheManager.live()
        let embeddingModelID = ModelManifest.embeddingGemma2TextModelID
        let embeddings = TextEmbeddingService.embeddingGemma2Text(cache: cache)
        let coldCompile = EmbeddingsColdCompile(service: embeddings) {
            cache.cachedModelIDs().contains(embeddingModelID)
        }
        let server = ModelListenerServer(
            embeddings: embeddings,
            configuration: ModelListenerConfiguration(idleTimeout: timeout),
            isCompilingEmbeddings: { await coldCompile.isCompiling() },
            cachedModelIDs: { AudioRuntimeCapabilities.cachedModels() + cache.cachedModelIDs() },
            loadClassifier: {
                try await D3MiniClassifier.load(cache: cache, idleTimeout: bucketTimeout, maxIdleBuckets: bucketLimit)
            }
            // No audio handlers are passed, so the server speaks and transcribes with this process's own models.
        )
        let handle = if let port {
            try await server.start(port: port)
        } else {
            try await server.start(boundSocketFD: LaunchdSocket.activate())
        }
        MLRuntimeLog.logger("serve").info(
            "Serving on port \(handle.port, privacy: .public), idle timeout \(timeout, privacy: .public)"
        )
        try await handle.waitUntilExit()
        return PermissionHostOneShotResult(exitCode: SmithExitCode.success.rawValue)
    }
}
