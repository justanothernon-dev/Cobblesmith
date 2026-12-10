import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic in-memory live-only `MessagesWatchEngine` for passive NDJSON watch tests.
final class FixtureMessagesWatchEngine: MessagesWatchEngine, @unchecked Sendable {
    private struct Handlers {
        let event: @Sendable (EngineWatchEvent) -> Void
        let warning: @Sendable (String, String) -> Void
        let fatal: @Sendable (String) -> Void
    }

    private let lock = NSLock()
    private var handlers: Handlers?
    private var conversations: [String: EngineConversationSnapshot]
    private var hydratedMessages: [String: EngineMessageSnapshot]
    private var preReadyEvents: [EngineWatchEvent]
    private var startCountValue = 0
    private var stopCountValue = 0
    private let snapshotDelay: Duration?

    var startCount: Int { lock.withLock { startCountValue } }
    var stopCount: Int { lock.withLock { stopCountValue } }

    /// `preReadyEvents` arrive the moment the subscription attaches, before `ready` is written.
    /// `snapshotDelay` holds every `conversationSnapshot` lookup open so tests can interleave events with it.
    init(
        conversations: [EngineConversationSnapshot] = [],
        hydratedMessages: [EngineMessageSnapshot] = [],
        preReadyEvents: [EngineWatchEvent] = [],
        snapshotDelay: Duration? = nil
    ) {
        self.conversations = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        self.hydratedMessages = Dictionary(uniqueKeysWithValues: hydratedMessages.map { ($0.id, $0) })
        self.preReadyEvents = preReadyEvents
        self.snapshotDelay = snapshotDelay
    }

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void {
        let initial = lock.withLock { () -> [EngineWatchEvent] in
            self.handlers = Handlers(event: onEvent, warning: onWarning, fatal: onFatalError)
            self.startCountValue += 1
            let queued = self.preReadyEvents
            self.preReadyEvents = []
            return queued
        }
        for event in initial {
            onEvent(event)
        }
        return { [weak self] in
            self?.lock.withLock {
                self?.handlers = nil
                self?.stopCountValue += 1
            }
        }
    }

    func sendLiveEvent(_ event: EngineWatchEvent) {
        lock.withLock { handlers }?.event(event)
    }

    func sendWarning(code: String, message: String) {
        lock.withLock { handlers }?.warning(code, message)
    }

    func sendFatalError(_ message: String) {
        lock.withLock { handlers }?.fatal(message)
    }

    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        _ = conversationId
        return lock.withLock { hydratedMessages[messageGuid] }
    }

    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        if let snapshotDelay { try? await Task.sleep(for: snapshotDelay) }
        return lock.withLock { conversations[conversationId] }
    }
}
