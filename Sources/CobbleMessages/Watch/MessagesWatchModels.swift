import Foundation
import SmithCore

/// All 9 NDJSON event types emitted by `cobble messages watch`.
public enum WatchEventType: String, Codable, Sendable, Equatable, CaseIterable {
    case ready
    case messageUpserted = "message.upserted"
    case messageUpdated = "message.updated"
    case messageDeleted = "message.deleted"
    case reactionUpserted = "reaction.upserted"
    case reactionDeleted = "reaction.deleted"
    case conversationUpdated = "conversation.updated"
    case conversationDeleted = "conversation.deleted"
    case warning
}

/// Options controlling `cobble messages watch`.
public struct MessagesWatchOptions: Sendable, Equatable {
    public let chatTargets: [String]
    public let afterRowId: Int64?
    public let eventTypes: Set<WatchEventType>?
    public let debounceMilliseconds: Int
    public let full: Bool

    public init(
        chatTargets: [String] = [],
        afterRowId: Int64? = nil,
        eventTypes: Set<WatchEventType>? = nil,
        debounceMilliseconds: Int = 250,
        full: Bool = false
    ) {
        self.chatTargets = chatTargets
        self.afterRowId = afterRowId
        self.eventTypes = eventTypes
        self.debounceMilliseconds = debounceMilliseconds
        self.full = full
    }
}

/// A row discovered in `chat.db` during `--after-rowid` downtime replay.
public struct ReplayRowSnapshot: Sendable, Equatable {
    public let rowId: Int64
    public let messageGuid: String
    public let conversationId: String

    public init(rowId: Int64, messageGuid: String, conversationId: String) {
        self.rowId = rowId
        self.messageGuid = messageGuid
        self.conversationId = conversationId
    }
}

/// Raw event emitted across the internal `MessagesWatchEngine` seam.
public enum EngineWatchEvent: Sendable, Equatable {
    case messageUpserted(conversationId: String, message: EngineMessageSnapshot)
    case messageUpdated(conversationId: String, message: EngineMessageSnapshot)
    case messageDeleted(conversationId: String, messageId: String)
    case reactionUpserted(conversationId: String, messageId: String, reaction: EngineReactionSnapshot)
    case reactionDeleted(conversationId: String, messageId: String, reaction: EngineReactionSnapshot)
    case conversationUpdated(conversationId: String, unread: Bool?, muted: Bool?, pinned: Bool?, title: String?)
    case conversationDeleted(conversationId: String)
}

/// Passive event stream, Message hydration, and row-ID replay for a single Messages database.
public protocol MessagesWatchEngine: Sendable {
    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64?
    func currentMaxMessageRowId() throws -> Int64
    func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot]

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void

    func hydrateMultipartMessages(
        conversationId: String,
        messageGuid: String
    ) async throws -> [EngineMessageSnapshot]

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void
    ) async throws -> @Sendable () async -> Void
    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot?
    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot?
}

public extension MessagesWatchEngine {
    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? { nil }

    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void {
        try await startWatching(onEvent: onEvent)
    }

    func hydrateMultipartMessages(conversationId: String, messageGuid: String) async throws -> [EngineMessageSnapshot] {
        try await hydrateMessage(conversationId: conversationId, messageGuid: messageGuid).map { [$0] } ?? []
    }
}

/// One Reaction as emitted by `messages watch` frames: the emoji and who sent it.
public struct MessageReactionItem: Codable, Sendable, Equatable {
    public let emoji: String
    public let sender: MessageParticipant

    public init(emoji: String, sender: MessageParticipant) {
        self.emoji = emoji
        self.sender = sender
    }
}
