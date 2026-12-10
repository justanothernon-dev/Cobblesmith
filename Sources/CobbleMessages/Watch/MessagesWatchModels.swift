import Foundation
import SmithCore

/// All 9 NDJSON event types emitted by `cobble messages watch`.
public enum WatchEventType: String, Encodable, Sendable, Equatable, CaseIterable {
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
    public var chatTargets: [String]
    /// `nil` emits every event type; `ready` and `warning` always emit.
    public var eventTypes: Set<WatchEventType>?
    public var debounceMilliseconds: Int

    public init(chatTargets: [String] = [], eventTypes: Set<WatchEventType>? = nil, debounceMilliseconds: Int = 250) {
        self.chatTargets = chatTargets
        self.eventTypes = eventTypes
        self.debounceMilliseconds = debounceMilliseconds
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

extension EngineWatchEvent {
    var type: WatchEventType {
        switch self {
        case .messageUpserted: .messageUpserted
        case .messageUpdated: .messageUpdated
        case .messageDeleted: .messageDeleted
        case .reactionUpserted: .reactionUpserted
        case .reactionDeleted: .reactionDeleted
        case .conversationUpdated: .conversationUpdated
        case .conversationDeleted: .conversationDeleted
        }
    }

    var conversationId: String {
        switch self {
        case let .messageUpserted(id, _), let .messageUpdated(id, _), let .messageDeleted(id, _),
             let .reactionUpserted(id, _, _), let .reactionDeleted(id, _, _),
             let .conversationUpdated(id, _, _, _, _), let .conversationDeleted(id):
            id
        }
    }
}

/// Live-only passive event stream and Message hydration for a single Messages database.
public protocol MessagesWatchEngine: Sendable {
    func startWatching(
        onEvent: @escaping @Sendable (EngineWatchEvent) -> Void,
        onWarning: @escaping @Sendable (String, String) -> Void,
        onFatalError: @escaping @Sendable (String) -> Void
    ) async throws -> @Sendable () async -> Void
    func hydrateMessage(conversationId: String, messageGuid: String) async throws -> EngineMessageSnapshot?
    func conversationSnapshot(conversationId: String) async throws -> EngineConversationSnapshot?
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
