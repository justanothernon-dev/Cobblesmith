import Foundation

/// Namespace for the Model Listener: the opt-in loopback HTTP service inside `cobble-ml`.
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

    /// Returns once the listener has stopped, either on its idle timeout or after `shutdown()`.
    public func waitUntilExit() async throws {
        try await onWait()
    }

    public func shutdown() async {
        await onShutdown()
    }
}
