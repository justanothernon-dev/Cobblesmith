import Foundation
import SmithCore
import SmithIdentity

/// Lifecycle seam for lazy secondary `Messages.app` startup, teardown, and primary-instance switching.
public protocol MessagesSecondaryController: Sendable {
    var isActive: Bool { get }
    var useSecondaryInstance: Bool { get }
    func ensureReady(primaryInstance: Bool) async throws
    func disposeSecondary() async throws
}

/// Serializes an async lifecycle transition without occupying a thread while another transition runs.
private actor MessagesLane {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async rethrows -> T {
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
        }
        return try await body()
    }
}

public final class MessagesWatchBroadcaster: MessagesWatchExtendedEngine, @unchecked Sendable {
    private struct Subscriber {
        let event: @Sendable (EngineWatchEvent) -> Void
        let warning: @Sendable (String, String) -> Void
        let fatal: @Sendable (String) -> Void
    }

    private let upstream: any MessagesWatchEngine
    private let lifecycle = MessagesLane()
    private let lock = NSLock()
    private var subscribers: [UUID: Subscriber] = [:]
    private var generation = UUID()
    private var failure: String?
    // Only accessed inside lifecycle.run.
    private var stop: (@Sendable () async -> Void)?

    public init(upstream: any MessagesWatchEngine) {
        self.upstream = upstream
    }

    public var subscriberCount: Int { lock.withLock { subscribers.count } }

    public func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        try await startWatching(onEvent: onEvent, onWarning: { _, _ in }, onFatalError: { _ in })
    }

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void {
        let id = UUID()
        try await lifecycle.run {
            try Task.checkCancellation()
            let (token, failure) = self.lock.withLock {
                self.subscribers[id] = Subscriber(event: onEvent, warning: onWarning, fatal: onFatalError)
                return (self.generation, self.failure)
            }
            if let failure { onFatalError(failure) }
            if self.stop == nil {
                do {
                    self.stop = try await self.startUpstream(token)
                } catch {
                    self.remove(id)
                    throw error
                }
            }
        }
        return { await self.unsubscribe(id) }
    }

    private func startUpstream(_ token: UUID) async throws -> @Sendable () async -> Void {
        let event: @Sendable (EngineWatchEvent) -> Void = { [weak self] event in
            self?.listeners(token).forEach { $0.event(event) }
        }
        if let extended = upstream as? any MessagesWatchExtendedEngine {
            return try await extended.startWatching(onEvent: event, onWarning: { [weak self] code, message in
                self?.listeners(token).forEach { $0.warning(code, message) }
            }, onFatalError: { [weak self] message in
                self?.listeners(token, failure: message).forEach { $0.fatal(message) }
            })
        }
        return try await upstream.startWatching(onEvent: event)
    }

    private func listeners(_ token: UUID, failure: String? = nil) -> [Subscriber] {
        lock.withLock {
            guard token == generation else { return [] }
            if let failure { self.failure = failure }
            return Array(subscribers.values)
        }
    }

    private func remove(_ id: UUID) {
        lock.withLock {
            subscribers[id] = nil
            if subscribers.isEmpty {
                generation = UUID()
                failure = nil
            }
        }
    }

    private func unsubscribe(_ id: UUID) async {
        await lifecycle.run {
            self.remove(id)
            if self.subscriberCount == 0 {
                await self.stop?()
                self.stop = nil
            }
        }
    }

    public func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        try await upstream.hydrateMessage(conversationId: conversationId, messageGuid: messageGuid)
    }

    func hydrateMultipartMessages(conversationId: String, messageGuid: String) async throws -> [EngineMessageSnapshot] {
        if let extended = upstream as? any MessagesWatchExtendedEngine {
            return try await extended.hydrateMultipartMessages(conversationId: conversationId, messageGuid: messageGuid)
        }
        return try await hydrateMessage(conversationId: conversationId, messageGuid: messageGuid).map { [$0] } ?? []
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

    private let advancedWriteEngine: (any MessagesAdvancedWriteEngine)?
    private let lane = MessagesLane()
    private let lock = NSLock()
    private var config: SmithConfig
    private var primary = false
    private var lastWrite: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?

    public init(
        readEngine: any MessagesReadEngine,
        writeEngine: any MessagesWriteEngine,
        advancedWriteEngine: (any MessagesAdvancedWriteEngine)? = nil,
        watchBroadcaster: MessagesWatchBroadcaster,
        contactResolver: ContactResolver,
        runtime: any WriteHostRuntime,
        secondaryController: any MessagesSecondaryController,
        config: SmithConfig = .default
    ) {
        self.readEngine = readEngine
        self.writeEngine = writeEngine
        self.advancedWriteEngine = advancedWriteEngine
        self.watchBroadcaster = watchBroadcaster
        self.contactResolver = contactResolver
        self.runtime = runtime
        self.secondaryController = secondaryController
        self.config = config
    }

    public var isSecondaryActive: Bool { secondaryController.isActive }
    public var currentPrimaryInstance: Bool { lock.withLock { primary } }

    public func updateConfig(_ config: SmithConfig) async {
        configDidReload(config)
    }

    /// The server calls this synchronously before admitting requests that use the new config snapshot.
    public func configDidReload(_ config: SmithConfig) {
        lock.withLock {
            self.config = config
            scheduleExpiry()
        }
    }

    // Called with lock held. The deadline is relative to write completion, including after a config reload.
    private func scheduleExpiry() {
        timer?.cancel()
        timer = nil
        guard let lastWrite, let seconds = config.messages.resolvedSecondaryIdleSeconds else { return }
        timer = Task { [weak self] in
            do {
                try await Task.sleep(until: lastWrite.advanced(by: .seconds(seconds)), clock: .continuous)
                guard let self else { return }
                try await lane.run {
                    try Task.checkCancellation()
                    try await self.secondaryController.disposeSecondary()
                    self.lock.withLock {
                        self.lastWrite = nil
                        self.scheduleExpiry()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                FileHandle.standardError.write(Data("Could not release secondary Messages: \(error)\n".utf8))
            }
        }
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
        try await withWriteMode(primaryInstance: primaryInstance, dryRun: dryRun) { config in
            try await operation(self.writeService(config))
        }
    }

    public func performWrite<Value: Sendable>(
        primaryInstance: Bool?, dryRun: Bool,
        _ operation: @Sendable (MessagesWriteService, MessagesAdvancedWriteService) async throws -> Value
    ) async throws -> Value {
        guard let advancedWriteEngine else { throw POSIXError(.ENOTSUP) }
        return try await withWriteMode(primaryInstance: primaryInstance, dryRun: dryRun) { config in
            let advanced = MessagesAdvancedWriteService(
                writeEngine: advancedWriteEngine, readEngine: self.writeReadEngine,
                contactResolver: self.contactResolver, runtime: self.runtime, config: config
            )
            return try await operation(self.writeService(config), advanced)
        }
    }

    private var writeReadEngine: any MessagesReadEngine {
        (writeEngine as? any MessagesReadEngine) ?? readEngine
    }

    private func writeService(_ config: SmithConfig) -> MessagesWriteService {
        MessagesWriteService(writeEngine: writeEngine, readEngine: writeReadEngine,
                             contactResolver: contactResolver, runtime: runtime, config: config)
    }

    private func withWriteMode<T: Sendable>(
        primaryInstance: Bool?, dryRun: Bool, operation: @Sendable (SmithConfig) async throws -> T
    ) async throws -> T {
        if dryRun { return try await operation(lock.withLock { config }) }
        return try await lane.run {
            try Task.checkCancellation()
            let config = self.lock.withLock {
                self.lastWrite = nil
                self.scheduleExpiry()
                return self.config
            }
            defer {
                self.lock.withLock {
                    self.lastWrite = self.secondaryController.isActive ? .now : nil
                    self.scheduleExpiry()
                }
            }
            let primary = primaryInstance ?? config.messages.primaryInstance
            try await self.secondaryController.ensureReady(primaryInstance: primary)
            self.lock.withLock { self.primary = primary }
            return try await operation(config)
        }
    }

    public func shutdown() async throws {
        try await lane.run {
            self.lock.withLock {
                self.lastWrite = nil
                self.scheduleExpiry()
            }
            try await self.secondaryController.disposeSecondary()
        }
    }

    /// Finalizes a one-shot `--direct` write, returning a stderr warning if secondary cleanup fails
    /// so callers surface leftover hidden Messages instances without discarding the Write Receipt.
    public func finalizeDirectWrite(
        dryRun: Bool,
        remainingSecondaryPIDs: @Sendable () -> [Int32] = { [] },
        shutdownEngine: @Sendable () async -> Void = {}
    ) async -> String? {
        guard !dryRun else { return nil }
        var warning: String?
        do {
            try await shutdown()
        } catch {
            let remaining = Array(Set(remainingSecondaryPIDs())).sorted()
            if remaining.isEmpty {
                warning = "Warning: failed to clean up hidden Messages ownership state: "
                    + "\(error.localizedDescription). Run cobble stop-host to reclaim any leftover instance.\n"
            } else {
                let list = remaining.map(String.init).joined(separator: ", ")
                let noun = remaining.count == 1 ? "process" : "processes"
                warning = "Warning: failed to clean up hidden Messages \(noun) (PID \(list)): "
                    + "\(error.localizedDescription). Run cobble stop-host to reclaim.\n"
            }
        }
        await shutdownEngine()
        return warning
    }
}

/// Upstream creates its controller on first UI dispatch, after the write service's guards have passed.
public final class LiveMessagesSecondaryController: MessagesSecondaryController, @unchecked Sendable {
    private let engine: LiveBeeperMessagesWriteEngine
    // The coordinator's write lane serializes journal recovery, mode selection and disposal.
    private var prepared = false
    public init(engine: LiveBeeperMessagesWriteEngine) { self.engine = engine }
    public var isActive: Bool { engine.runtime.hasRecordedSecondaries }
    public var useSecondaryInstance: Bool { !engine.session.primary }

    public func ensureReady(primaryInstance: Bool) async throws {
        if !prepared || primaryInstance {
            try disposeJournal()
        } else {
            try engine.runtime.reclaimOrphanedSecondaries()
        }
        _ = try engine.session.api()
        try engine.session.select(primary: primaryInstance, runtime: engine.runtime)
        if !primaryInstance && !prepared {
            try engine.runtime.prepareSecondaryJournal()
            prepared = true
        }
    }

    public func disposeSecondary() async throws {
        try disposeJournal()
    }

    private func disposeJournal() throws {
        try engine.runtime.cleanOwnershipJournal()
        prepared = false
    }
}
