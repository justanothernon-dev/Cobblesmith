import Foundation
import SmithCore

/// Serializes async lifecycle transitions (idle disposal, config-timed expiry, writes, shutdown and watch
/// subscription changes) without occupying a thread while another transition runs.
actor MessagesLane {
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

/// Fans one upstream Beeper event watcher out to every attached `watch` subscriber. Subscribe and
/// unsubscribe share one `MessagesLane`, so the upstream watcher starts once and stops after the last leaves.
public final class MessagesWatchBroadcaster: MessagesWatchEngine, @unchecked Sendable {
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

    public func currentMaxMessageRowId() throws -> Int64 {
        try upstream.currentMaxMessageRowId()
    }

    public func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        try upstream.rowsAfter(rowId: rowId, conversationGuids: conversationGuids)
    }

    public func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? {
        try upstream.unjoinedMinimumRowId(after: rowId)
    }

    public func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        try await startWatching(onEvent: onEvent, onWarning: { _, _ in }, onFatalError: { _ in })
    }

    public func startWatching(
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
        return try await upstream.startWatching(onEvent: event, onWarning: { [weak self] code, message in
            self?.listeners(token).forEach { $0.warning(code, message) }
        }, onFatalError: { [weak self] message in
            self?.listeners(token, failure: message).forEach { $0.fatal(message) }
        })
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

    public func hydrateMultipartMessages(conversationId: String, messageGuid: String) async throws
        -> [EngineMessageSnapshot] {
        try await upstream.hydrateMultipartMessages(conversationId: conversationId, messageGuid: messageGuid)
    }

    public func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        try await upstream.conversationSnapshot(conversationId: conversationId)
    }
}
