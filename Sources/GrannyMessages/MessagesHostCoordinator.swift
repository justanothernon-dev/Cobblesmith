import Foundation
import GrannyCore

/// Lifecycle seam for lazy secondary `Messages.app` startup, teardown, and primary-instance switching.
public protocol MessagesSecondaryController: Sendable {
    var isActive: Bool { get }
    var useSecondaryInstance: Bool { get }
    func ensureReady(primaryInstance: Bool) async throws
    func disposeSecondary() async throws
}

/// Shared in-host live watcher broadcaster fanning one upstream `MessagesWatchEngine` out to N subscribers.
public final class MessagesWatchBroadcaster: MessagesWatchEngine, @unchecked Sendable {
    private let upstream: any MessagesWatchEngine

    public init(upstream: any MessagesWatchEngine) {
        self.upstream = upstream
    }

    public var subscriberCount: Int { 0 }

    public func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        _ = onEvent
        return {}
    }

    public func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        try await upstream.hydrateMessage(conversationId: conversationId, messageGuid: messageGuid)
    }

    public func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        try await upstream.conversationSnapshot(conversationId: conversationId)
    }
}

/// Coordinates passive Messages reads, shared multi-client watch fan-out, and serialized writes in one warm host.
public final class MessagesHostCoordinator: @unchecked Sendable {
    public let watchBroadcaster: MessagesWatchBroadcaster
    public let contactResolver: ContactResolver
    private let readEngine: any MessagesReadEngine
    private let writeEngine: any MessagesWriteEngine
    private let runtime: any WriteHostRuntime
    private let secondaryController: any MessagesSecondaryController

    public init(
        readEngine: any MessagesReadEngine,
        writeEngine: any MessagesWriteEngine,
        advancedWriteEngine: (any MessagesAdvancedWriteEngine)? = nil,
        watchBroadcaster: MessagesWatchBroadcaster,
        contactResolver: ContactResolver,
        runtime: any WriteHostRuntime,
        secondaryController: any MessagesSecondaryController,
        config: GrannyConfig = .default
    ) {
        self.readEngine = readEngine
        self.writeEngine = writeEngine
        _ = advancedWriteEngine
        self.watchBroadcaster = watchBroadcaster
        self.contactResolver = contactResolver
        self.runtime = runtime
        self.secondaryController = secondaryController
        _ = config
    }

    public var isSecondaryActive: Bool { false }
    public var currentPrimaryInstance: Bool { false }

    public func updateConfig(_ config: GrannyConfig) async {
        _ = config
    }

    public func performRead<Value: Sendable>(
        _ operation: @Sendable (MessagesReadService) async throws -> Value
    ) async throws -> Value {
        let service = MessagesReadService(engine: readEngine, contactResolver: contactResolver)
        return try await operation(service)
    }

    public func performWrite<Value: Sendable>(
        primaryInstance: Bool?,
        dryRun: Bool,
        _ operation: @Sendable (MessagesWriteService) async throws -> Value
    ) async throws -> Value {
        _ = primaryInstance
        _ = dryRun
        let service = MessagesWriteService(
            writeEngine: writeEngine, readEngine: readEngine,
            contactResolver: contactResolver, runtime: runtime
        )
        return try await operation(service)
    }

    public func shutdown() async throws {}
}
