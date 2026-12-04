import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic in-memory `MessagesWatchEngine` for passive NDJSON watch tests.
final class FixtureMessagesWatchEngine: WatchEngineFixture, @unchecked Sendable {
    let store: FixtureMessagesWatchStore
    private let lock = NSLock()
    private var handler: (@Sendable (EngineWatchEvent) -> Void)?
    private var conversations: [String: EngineConversationSnapshot]
    private var hydratedMessages: [String: EngineMessageSnapshot]
    private var preReadyEvents: [EngineWatchEvent]
    private var stopCountValue = 0

    var stopCount: Int { lock.withLock { stopCountValue } }

    init(
        store: FixtureMessagesWatchStore = .init(),
        conversations: [EngineConversationSnapshot] = [],
        hydratedMessages: [EngineMessageSnapshot] = [],
        preReadyEvents: [EngineWatchEvent] = []
    ) {
        self.store = store
        self.conversations = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        self.hydratedMessages = Dictionary(uniqueKeysWithValues: hydratedMessages.map { ($0.id, $0) })
        self.preReadyEvents = preReadyEvents
    }

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void {
        let initial = lock.withLock { () -> [EngineWatchEvent] in
            self.handler = onEvent
            let queued = self.preReadyEvents
            self.preReadyEvents = []
            return queued
        }
        for event in initial {
            onEvent(event)
        }
        return { [weak self] in
            self?.lock.withLock {
                self?.handler = nil
                self?.stopCountValue += 1
            }
        }
    }

    func sendLiveEvent(_ event: EngineWatchEvent) {
        let active = lock.withLock { handler }
        active?(event)
    }

    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        _ = conversationId
        return lock.withLock { hydratedMessages[messageGuid] }
    }

    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        lock.withLock { conversations[conversationId] }
    }
}
