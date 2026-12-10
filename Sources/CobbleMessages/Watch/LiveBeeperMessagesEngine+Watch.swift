import Foundation
import SmithCore
import IMessage
import PlatformSDK
import SmithIdentity

/// Live `MessagesWatchEngine` over Beeper's event watcher. Passive: it subscribes from the current database
/// state and never calls `onThreadSelected`, so it sends no read receipts and changes no unread state.
struct LiveBeeperMessagesWatchEngine: MessagesWatchEngine {
    private static let tapbackKeys = ["dislike", "emphasize", "question", "sticker", "heart", "laugh", "like"]

    private let stateDirectory: URL
    private let chatStore: SQLiteChatStore

    init(
        stateDirectory: URL = LiveBeeperMessagesEngine.defaultStateDirectory(),
        chatStore: SQLiteChatStore = SQLiteChatStore()
    ) {
        self.stateDirectory = stateDirectory
        self.chatStore = chatStore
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
            for mapped in await map(batch: events, onWarning: onWarning) {
                onEvent(mapped)
            }
        }
        do {
            try await api.startEventWatchingFromCurrentState()
        } catch {
            BeeperPlatformSession.shared.setErrorObserver(nil)
            await IMessageHost.stopEventWatching()
            throw error
        }
        return {
            BeeperPlatformSession.shared.setErrorObserver(nil)
            if IMessageHost.isEventWatching { await IMessageHost.stopEventWatching() }
        }
    }

    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot? {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        guard let message = try await api.getMessage(threadID: conversationId, messageID: messageGuid) else {
            return nil
        }
        return snapshot(message, threadId: conversationId, rowIds: rowIds(for: [message.id]))
    }

    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot? {
        let api = try BeeperPlatformSession.shared.api(stateDirectory: stateDirectory)
        return try await api.getThread(threadID: conversationId).map(LiveBeeperMessagesEngine.snapshot(thread:))
    }
}

// MARK: - Beeper server event mapping

extension LiveBeeperMessagesWatchEngine {
    /// A typed reaction removal (`MessageMapper+Associated`) that arrived as an action Message, keyed by the
    /// complete tuple a `.deleteMessageReactions` ID must match.
    struct TypedReactionRemoval: Equatable {
        let threadID: String
        let targetMessageID: String
        let participantID: String
        let reactionKey: String
        let isEmoji: Bool
    }

    /// Delivery-state keys a read receipt or send confirmation patches on its own; such a patch changes no
    /// content the watch reports, so it is dropped before any hydration.
    private static let readStatePatchKeys: Set<String> = ["id", "seen", "behavior", "isDelivered", "isErrored"]

    /// Maps one event on its own; a reaction removal is then paired with nothing from its callback batch.
    func map(
        _ event: ServerEvent,
        onWarning: @Sendable (String, String) -> Void = { _, _ in }
    ) async -> [EngineWatchEvent] {
        await map(batch: [event], onWarning: onWarning)
    }

    /// Maps one `subscribeToEvents` callback batch. Typing, presence, toast and refresh events carry no Message
    /// state and map to nothing. Each `.deleteMessageReactions` ID consumes at most one same-batch typed removal.
    func map(
        batch events: [ServerEvent],
        onWarning: @Sendable (String, String) -> Void = { _, _ in }
    ) async -> [EngineWatchEvent] {
        var removals = Self.typedRemovals(in: events)
        var mapped: [EngineWatchEvent] = []
        for event in events {
            switch event {
            case let .upsertMessages(threadID, messages):
                // Reaction rows arrive a second time as action Messages; the reaction events already cover them.
                let kept = messages.filter { !Self.isReactionAction($0) }
                let rowIds = rowIds(for: kept.map(\.id), onWarning: onWarning)
                mapped += kept.map {
                    .messageUpserted(conversationId: threadID,
                                     message: snapshot($0, threadId: threadID, rowIds: rowIds, onWarning: onWarning))
                }
            case let .updateMessages(threadID, patches):
                mapped += await mapMessageUpdates(threadID: threadID, patches: patches, onWarning: onWarning)
            case let .deleteMessages(threadID, ids):
                mapped += ids.map { .messageDeleted(conversationId: threadID, messageId: $0) }
            case let .upsertMessageReactions(threadID, messageID, reactions):
                mapped += reactions.map {
                    let reaction = EngineReactionSnapshot(
                        reactionKey: $0.reactionKey,
                        participantHandle: $0.participantID,
                        isEmoji: $0.emoji ?? false
                    )
                    return .reactionUpserted(conversationId: threadID, messageId: messageID, reaction: reaction)
                }
            case let .deleteMessageReactions(threadID, messageID, ids):
                mapped += ids.compactMap { identifier in
                    Self.reactionRemoval(
                        identifier, threadID: threadID, messageID: messageID, removals: &removals, onWarning: onWarning
                    )
                }
            case let .stateSyncThread(id, patch):
                mapped.append(Self.conversationUpdate(id: id, patch: patch))
            case let .deleteThreads(ids):
                mapped += ids.map { .conversationDeleted(conversationId: $0) }
            default:
                continue
            }
        }
        return mapped
    }

    private func mapMessageUpdates(
        threadID: String,
        patches: [[String: Any]],
        onWarning: @Sendable (String, String) -> Void
    ) async -> [EngineWatchEvent] {
        var events: [EngineWatchEvent] = []
        for patch in patches where !Self.isReadStateOnly(patch) {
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

    /// A read receipt or delivery confirmation alone (an errored send still counts as a change).
    static func isReadStateOnly(_ patch: [String: Any]) -> Bool {
        Set(patch.keys).isSubset(of: readStatePatchKeys) && (patch["isErrored"] as? Bool) != true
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
            title: MessagesReadRendering.nonEmptyTitle(patch["title"] as? String)
        )
    }

    static func typedRemovals(in events: [ServerEvent]) -> [TypedReactionRemoval] {
        events.flatMap { event -> [TypedReactionRemoval] in
            guard case let .upsertMessages(threadID, messages) = event else { return [] }
            return messages.compactMap { message in
                guard case let .messageReactionDeleted(action)? = message.action,
                      let target = action.messageID ?? message.linkedMessageID,
                      let participant = action.participantID, !participant.isEmpty,
                      let key = action.reactionKey, !key.isEmpty else { return nil }
                return TypedReactionRemoval(
                    threadID: threadID, targetMessageID: target, participantID: participant, reactionKey: key,
                    isEmoji: action.emoji ?? !tapbackKeys.contains(key)
                )
            }
        }
    }

    /// Beeper names a removed reaction only by its ID, the participant ID followed by the reaction key. A
    /// same-batch typed removal with that exact tuple is preferred (and consumed); otherwise the ID is parsed
    /// only when it ends in a classic key after a real Handle or in a custom emoji. `nil` means unreadable.
    /// A `reaction.deleted` event, or an `unkeyed_reaction_removal` warning (and `nil`) when the ID is unreadable.
    private static func reactionRemoval(
        _ identifier: String,
        threadID: String,
        messageID: String,
        removals: inout [TypedReactionRemoval],
        onWarning: (String, String) -> Void
    ) -> EngineWatchEvent? {
        guard let reaction = removedReaction(identifier, threadID: threadID, messageID: messageID, removals: &removals)
        else {
            onWarning("unkeyed_reaction_removal", "A Reaction was removed from Message \(messageID) in \(threadID) "
                + "without a readable reaction key; refresh that thread to see its Reactions.")
            return nil
        }
        return .reactionDeleted(conversationId: threadID, messageId: messageID, reaction: reaction)
    }

    static func removedReaction(
        _ identifier: String,
        threadID: String,
        messageID: String,
        removals: inout [TypedReactionRemoval]
    ) -> EngineReactionSnapshot? {
        if let index = removals.firstIndex(where: {
            $0.threadID == threadID && $0.targetMessageID == messageID
                && $0.participantID + $0.reactionKey == identifier
        }) {
            let typed = removals.remove(at: index)
            return EngineReactionSnapshot(
                reactionKey: typed.reactionKey, participantHandle: typed.participantID, isEmoji: typed.isEmoji
            )
        }
        return reaction(fromID: identifier)
    }

    static func reaction(fromID identifier: String) -> EngineReactionSnapshot? {
        for key in tapbackKeys where identifier.hasSuffix(key) {
            let handle = String(identifier.dropLast(key.count))
            if HandleKeys.looksLikeHandle(handle) {
                return EngineReactionSnapshot(reactionKey: key, participantHandle: handle)
            }
        }
        // A trailing single emoji cluster (including keycap sequences) after a valid Handle is a custom emoji reaction.
        guard let last = identifier.last else { return nil }
        let emoji = String(last)
        let handle = String(identifier.dropLast())
        let scalars = emoji.unicodeScalars
        let isNonASCIIEmoji = scalars.contains { $0.properties.isEmoji && !$0.isASCII }
        let isKeycap = scalars.first.map { "0123456789#*".unicodeScalars.contains($0) } == true
            && scalars.contains("\u{20E3}")
        guard HandleKeys.looksLikeHandle(handle), isNonASCIIEmoji || isKeycap else { return nil }
        return EngineReactionSnapshot(reactionKey: emoji, participantHandle: handle, isEmoji: true)
    }

    private static func isReactionAction(_ message: PlatformSDK.Message) -> Bool {
        switch message.action {
        case .messageReactionCreated, .messageReactionDeleted:
            return true
        default:
            return false
        }
    }

    /// Beeper exposes no SQLite row IDs, so real `message.ROWID` values are batch-loaded keyed by bare GUID
    /// (multipart IDs such as `GUID_1` share their row's GUID).
    private func rowIds(
        for messageIDs: [String],
        onWarning: (String, String) -> Void = { _, _ in }
    ) -> [String: Int64] {
        guard !messageIDs.isEmpty else { return [:] }
        do {
            return try chatStore.messageRowIds(guids: messageIDs.map { messageGUID(fromID: $0) })
        } catch {
            onWarning("rowid_lookup_failed", "ROWID lookup failed for \(messageIDs.count) Message(s).")
            return [:]
        }
    }

    /// The row ID is 0 when the GUID is not (yet) in `chat.db`.
    private func snapshot(
        _ message: PlatformSDK.Message,
        threadId: String,
        rowIds: [String: Int64],
        onWarning: (String, String) -> Void = { _, _ in }
    ) -> EngineMessageSnapshot {
        let mapped = LiveBeeperMessagesEngine.snapshot(message: message, threadId: threadId)
        let rowId = rowIds[messageGUID(fromID: mapped.id)]
        if rowId == nil { onWarning("rowid_lookup_failed", "ROWID missing for Message \(mapped.id).") }
        return EngineMessageSnapshot(
            id: mapped.id,
            rowId: rowId ?? 0,
            threadId: mapped.threadId,
            timestamp: mapped.timestamp,
            editedTimestamp: mapped.editedTimestamp,
            senderHandle: mapped.senderHandle,
            isFromMe: mapped.isFromMe,
            text: mapped.text,
            attachments: mapped.attachments,
            reactions: mapped.reactions,
            links: mapped.links,
            buttons: mapped.buttons,
            linkedMessageId: mapped.linkedMessageId,
            isDeleted: mapped.isDeleted,
            isAction: mapped.isAction
        )
    }
}
