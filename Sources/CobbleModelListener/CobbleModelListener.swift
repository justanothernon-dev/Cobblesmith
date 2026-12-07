import CobbleMLModels
import Foundation
import SmithCore
import SmithMLContract

public enum CobbleModelListener {}

public struct ModelListenerConfiguration: Sendable, Equatable {
    public let idleTimeout: Duration
    public let retryAfterSeconds: Int

    public init(idleTimeout: Duration = .seconds(900), retryAfterSeconds: Int = 30) {
        self.idleTimeout = idleTimeout
        self.retryAfterSeconds = retryAfterSeconds
    }
}

public struct ModelListenerHandle: Sendable {
    public let port: Int
    private let onWait: @Sendable () async throws -> Void
    private let onShutdown: @Sendable () async -> Void

    public init(
        port: Int,
        onWait: @escaping @Sendable () async throws -> Void,
        onShutdown: @escaping @Sendable () async -> Void
    ) {
        self.port = port
        self.onWait = onWait
        self.onShutdown = onShutdown
    }

    public func waitUntilExit() async throws {
        try await onWait()
    }

    public func shutdown() async {
        await onShutdown()
    }
}

public final class ModelListenerServer: Sendable {
    public let configuration: ModelListenerConfiguration

    public init(
        embeddings: TextEmbeddingService,
        configuration: ModelListenerConfiguration = .init(),
        isCompilingEmbeddings: @escaping @Sendable () async -> Bool = { false },
        cachedModelIDs: @escaping @Sendable () -> [String] = { [] }
    ) {
        self.configuration = configuration
        _ = (embeddings, isCompilingEmbeddings, cachedModelIDs)
    }

    public func start(port: Int) async throws -> ModelListenerHandle {
        _ = port
        throw SmithError(code: "not_implemented", message: "ModelListenerServer.start(port:) pending Slice 2B")
    }

    public func start(boundSocketFD: Int32) async throws -> ModelListenerHandle {
        _ = boundSocketFD
        throw SmithError(code: "not_implemented", message: "ModelListenerServer.start(boundSocketFD:) pending Slice 2B")
    }
}
