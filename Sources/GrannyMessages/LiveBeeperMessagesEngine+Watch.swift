import Foundation
import GrannyCore
import IMessage
import PlatformSDK

protocol MessagesWatchExtendedEngine: MessagesWatchEngine {
    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void

    func hydrateMultipartMessages(
        conversationId: String,
        messageGuid: String
    ) async throws -> [EngineMessageSnapshot]
}

/// Live `MessagesWatchEngine` over Beeper's event watcher. Passive: it subscribes from the current database
/// state and never calls `onThreadSelected`, so it sends no read receipts and changes no unread state.
public struct LiveBeeperMessagesWatchEngine: MessagesWatchExtendedEngine {
    private static let tapbackKeys = ["dislike", "emphasize", "question", "sticker", "heart", "laugh", "like"]

    private let stateDirectory: URL
    private let chatStore: SQLiteChatStore

    public init(
        stateDirectory: URL = LiveBeeperMessagesEngine.defaultStateDirectory(),
        chatStore: SQLiteChatStore = SQLiteChatStore()
    ) {
        self.stateDirectory = stateDirectory
        self.chatStore = chatStore
    }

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
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        BeeperPlatformSession.shared.setErrorObserver { message in
            if message.localizedCaseInsensitiveContains("event watcher died") {
                onFatalError(message)
            } else {
                onWarning("watcher_warning", message)
            }
        }
        api.subscribeToEvents { events in
            for event in events {
                for mapped in await map(event, onWarning: onWarning) {
                    onEvent(mapped)
                }
            }
        }
        do {
            try await api.startEventWatchingFromCurrentState()
        } catch {
            BeeperPlatformSession.shared.setErrorObserver(nil)
            await IMessageHost.stopEventWatching()
            throw error
        }
        BeeperPlatformSession.shared.setWatcherActive(true)
        return {
            BeeperPlatformSession.shared.setErrorObserver(nil)
            BeeperPlatformSession.shared.setWatcherActive(false)
            await IMessageHost.stopEventWatching()
        }
    }

    public func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        guard let message = try await api.getMessage(threadID: conversationId, messageID: messageGuid) else {
            return nil
        }
        return snapshot(message, threadId: conversationId)
    }

    /// Hydrates subject (`_-1`), primary (bare), and indexed (`_1`, `_2`, ...) parts for a SQLite row.
    func hydrateMultipartMessages(
        conversationId: String,
        messageGuid: String
    ) async throws -> [EngineMessageSnapshot] {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        let rawParts = try await LiveBeeperMessagesEngine.hydrateAllParts(
            api, threadID: conversationId, messageGuid: messageGuid
        )
        return rawParts.map { snapshot($0, threadId: conversationId) }
    }

    public func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        return try await api.getThread(threadID: conversationId).map(LiveBeeperMessagesEngine.snapshot(thread:))
    }
}

// MARK: - Beeper server event mapping

extension LiveBeeperMessagesWatchEngine {
    /// Typing, presence, toast and refresh events carry no Message state and map to nothing.
    func map(
        _ event: ServerEvent,
        onWarning: @Sendable (String, String) -> Void = { _, _ in }
    ) async -> [EngineWatchEvent] {
        switch event {
        case let .upsertMessages(threadID, messages):
            // Reaction rows arrive a second time as action Messages; the reaction events already cover them.
            return messages.filter { !Self.isReactionAction($0) }.map {
                .messageUpserted(conversationId: threadID,
                                 message: snapshot($0, threadId: threadID, onWarning: onWarning))
            }
        case let .updateMessages(threadID, patches):
            return await mapMessageUpdates(threadID: threadID, patches: patches, onWarning: onWarning)
        case let .deleteMessages(threadID, ids):
            return ids.map { .messageDeleted(conversationId: threadID, messageId: $0) }
        case let .upsertMessageReactions(threadID, messageID, reactions):
            return reactions.map {
                let reaction = EngineReactionSnapshot(
                    reactionKey: $0.reactionKey,
                    participantHandle: $0.participantID,
                    isEmoji: $0.emoji ?? false
                )
                return .reactionUpserted(conversationId: threadID, messageId: messageID, reaction: reaction)
            }
        case let .deleteMessageReactions(threadID, messageID, ids):
            return ids.map {
                .reactionDeleted(conversationId: threadID, messageId: messageID, reaction: Self.reaction(fromID: $0))
            }
        case let .stateSyncThread(id, patch):
            return [Self.conversationUpdate(id: id, patch: patch)]
        case let .deleteThreads(ids):
            return ids.map { .conversationDeleted(conversationId: $0) }
        default:
            return []
        }
    }

    private func mapMessageUpdates(
        threadID: String,
        patches: [[String: Any]],
        onWarning: @Sendable (String, String) -> Void
    ) async -> [EngineWatchEvent] {
        var events: [EngineWatchEvent] = []
        for patch in patches {
            guard let messageID = patch["id"] as? String else { continue }
            // Full unsends set `isDeleted: true`; partial unsends set action "{{sender}} unsent a message".
            let isPartialUnsendPatch = (patch["isAction"] as? Bool) == true
                && (patch["text"] as? String) == "{{sender}} unsent a message"
            if (patch["isDeleted"] as? Bool) == true || isPartialUnsendPatch {
                events.append(.messageDeleted(conversationId: threadID, messageId: messageID))
                continue
            }
            do {
                guard let message = try await hydrateMessage(conversationId: threadID, messageGuid: messageID) else {
                    onWarning("update_unreadable", "Updated Message \(messageID) could not be read.")
                    continue
                }
                if message.isDeleted || (message.isAction && message.text == "{{sender}} unsent a message") {
                    events.append(.messageDeleted(conversationId: threadID, messageId: message.id))
                } else {
                    events.append(.messageUpdated(conversationId: threadID, message: message))
                }
            } catch {
                onWarning("update_unreadable", "Updated Message \(messageID) failed to load: \(error)")
            }
        }
        return events
    }

    /// Beeper gives a thread patch as loose JSON; only the fields the watch reports are read from it.
    static func conversationUpdate(id: String, patch: [String: Any]) -> EngineWatchEvent {
        var muted: Bool?
        if let mutedUntil = patch["mutedUntil"] {
            muted = !(mutedUntil is NSNull)
        }
        return .conversationUpdated(
            conversationId: id,
            unread: (patch["isUnread"] as? Bool) ?? (patch["isMarkedUnread"] as? Bool),
            muted: muted,
            pinned: patch["isPinned"] as? Bool,
            title: patch["title"] as? String
        )
    }

    /// Beeper names a removed reaction only by its ID, the participant Handle followed by the reaction key.
    static func reaction(fromID identifier: String) -> EngineReactionSnapshot {
        for key in tapbackKeys where identifier.hasSuffix(key) && identifier.count > key.count {
            return EngineReactionSnapshot(reactionKey: key, participantHandle: String(identifier.dropLast(key.count)))
        }
        // Handles are ASCII, so a trailing non-ASCII run is a custom emoji reaction.
        let emoji = String(identifier.reversed().prefix { !$0.isASCII }.reversed())
        let handle = String(identifier.dropLast(emoji.count))
        return EngineReactionSnapshot(reactionKey: emoji, participantHandle: handle, isEmoji: !emoji.isEmpty)
    }

    private static func isReactionAction(_ message: PlatformSDK.Message) -> Bool {
        switch message.action {
        case .messageReactionCreated, .messageReactionDeleted:
            return true
        default:
            return false
        }
    }

    /// Beeper exposes no SQLite row IDs, so the real `message.ROWID` is looked up by GUID (0 when unknown).
    private func snapshot(
        _ message: PlatformSDK.Message,
        threadId: String,
        onWarning: (String, String) -> Void = { _, _ in }
    ) -> EngineMessageSnapshot {
        let mapped = LiveBeeperMessagesEngine.snapshot(message: message, threadId: threadId)
        let rowId: Int64
        do {
            if let found = try chatStore.messageRowId(guid: mapped.id) {
                rowId = found
            } else {
                onWarning("rowid_lookup_failed", "ROWID missing for Message \(mapped.id).")
                rowId = 0
            }
        } catch {
            onWarning("rowid_lookup_failed", "ROWID lookup failed for Message \(mapped.id).")
            rowId = 0
        }
        return EngineMessageSnapshot(
            id: mapped.id,
            rowId: rowId,
            threadId: mapped.threadId,
            timestamp: mapped.timestamp,
            editedTimestamp: mapped.editedTimestamp,
            senderHandle: mapped.senderHandle,
            isFromMe: mapped.isFromMe,
            text: mapped.text,
            attachments: mapped.attachments,
            reactions: mapped.reactions,
            linkedMessageId: mapped.linkedMessageId,
            isDeleted: mapped.isDeleted,
            isAction: mapped.isAction
        )
    }
}

/// Deterministic in-memory `MessagesWatchEngine` for passive NDJSON watch tests.
public final class FixtureMessagesWatchEngine: MessagesWatchEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (EngineWatchEvent) -> Void)?
    private var conversations: [String: EngineConversationSnapshot]
    private var hydratedMessages: [String: EngineMessageSnapshot]
    private var preReadyEvents: [EngineWatchEvent]
    private var stopCountValue = 0

    public var stopCount: Int { lock.withLock { stopCountValue } }

    public init(
        conversations: [EngineConversationSnapshot] = [],
        hydratedMessages: [EngineMessageSnapshot] = [],
        preReadyEvents: [EngineWatchEvent] = []
    ) {
        self.conversations = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        self.hydratedMessages = Dictionary(uniqueKeysWithValues: hydratedMessages.map { ($0.id, $0) })
        self.preReadyEvents = preReadyEvents
    }

    public func startWatching(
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

    public func sendLiveEvent(_ event: EngineWatchEvent) {
        let active = lock.withLock { handler }
        active?(event)
    }

    public func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        _ = conversationId
        return lock.withLock { hydratedMessages[messageGuid] }
    }

    public func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        lock.withLock { conversations[conversationId] }
    }
}
