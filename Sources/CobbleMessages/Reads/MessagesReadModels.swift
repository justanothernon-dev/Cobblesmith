import Foundation
import SmithCore

/// A deduplicated Conversation participant referenced by Handle from Turns, Messages, and Reactions.
public struct MessageParticipant: Codable, Sendable, Equatable, Identifiable {
    public var id: String { handle }
    public let handle: String
    public let name: String?
    /// `true` for the signed-in user; `nil` (omitted) for everyone else.
    public let isSelf: Bool?

    public init(handle: String, name: String? = nil, isSelf: Bool = false) {
        self.handle = handle
        self.name = name
        self.isSelf = isSelf ? true : nil
    }
}

/// Line-1 keys `cobble messages` reads emit beside `SmithOutcome` only when non-default.
public struct MessagesOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    public let automatedHidden: Int?
    public let contactsAccess: String?

    public init(automatedHidden: Int? = nil, contactsAccess: String? = nil) {
        self.automatedHidden = (automatedHidden ?? 0) > 0 ? automatedHidden : nil
        self.contactsAccess = contactsAccess == "granted" ? nil : contactsAccess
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

/// Identical Reactions on one Message grouped under their emoji, with sender names (Handle fallback).
public struct MessageReactionGroup: Codable, Sendable, Equatable {
    public let count: Int
    public let emoji: String
    public let senders: [String]

    public init(count: Int, emoji: String, senders: [String]) {
        self.count = count
        self.emoji = emoji
        self.senders = senders
    }
}

/// A Message attachment carrying a real local filesystem path or `loading: true` when undownloaded.
public struct MessageAttachmentItem: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let path: String?
    public let mime: String?
    public let fileName: String?
    public let fileSize: Int64?
    public let voiceNote: Bool?
    public let loading: Bool?

    public init(
        id: String,
        type: String,
        path: String? = nil,
        mime: String? = nil,
        fileName: String? = nil,
        fileSize: Int64? = nil,
        voiceNote: Bool = false,
        loading: Bool = false
    ) {
        self.id = id
        self.type = type
        self.path = path
        self.mime = mime
        self.fileName = fileName
        self.fileSize = fileSize
        self.voiceNote = voiceNote ? true : nil
        self.loading = loading ? true : nil
    }

    /// The `summary` view keeps what identifies and opens an attachment and drops MIME type and size.
    func summarized() -> MessageAttachmentItem {
        MessageAttachmentItem(
            id: id, type: type, path: path, fileName: fileName, voiceNote: voiceNote == true, loading: loading == true
        )
    }
}

/// A single Message inside a Turn (or standalone in search/watch output).
public struct MessageItem: Codable, Sendable, Equatable {
    public let id: String
    public let timestamp: String
    /// Set outside a Turn (search hits and watch frames); a Turn carries the sender once.
    public let from: MessageParticipant?
    public let text: String?
    public let attachments: [MessageAttachmentItem]?
    public let reactions: [MessageReactionGroup]?
    public let threadRootId: String?
    public let editedAt: String?
    public let isDeleted: Bool?

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp = "at"
        case from
        case text
        case attachments
        case reactions
        case threadRootId
        case editedAt
        case isDeleted
    }

    public init(
        id: String,
        timestamp: String,
        from: MessageParticipant? = nil,
        text: String? = nil,
        attachments: [MessageAttachmentItem] = [],
        reactions: [MessageReactionGroup] = [],
        threadRootId: String? = nil,
        editedAt: String? = nil,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.from = from
        self.text = text
        self.attachments = attachments.isEmpty ? nil : attachments
        self.reactions = reactions.isEmpty ? nil : reactions
        self.threadRootId = threadRootId
        self.editedAt = editedAt
        self.isDeleted = isDeleted ? true : nil
    }
}

/// A contiguous sequence of Messages from one sender inside a Conversation.
public struct MessageTurn: Codable, Sendable, Equatable {
    public let from: MessageParticipant
    public let messages: [MessageItem]

    public init(from: MessageParticipant, messages: [MessageItem]) {
        self.from = from
        self.messages = messages
    }
}

/// Inline per-Conversation error retained in partial batch reads.
public struct ConversationInlineError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Unified Conversation read item shared by `unread`, `recent`, `owe`, and `thread`.
public struct ConversationReadItem: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let title: String?
    public let label: String?
    public let participantCount: Int
    public let latestMessageId: String?
    public let unread: Bool?
    public let unreadCount: Int?
    public let markedUnread: Bool?
    public let reactionOnly: Bool?
    public let automated: Bool?
    public let windowEmpty: Bool?
    public let participants: [MessageParticipant]?
    public let turns: [MessageTurn]
    public let error: ConversationInlineError?

    public init(
        id: String,
        type: String,
        title: String? = nil,
        label: String? = nil,
        participantCount: Int = 0,
        latestMessageId: String? = nil,
        unread: Bool = false,
        unreadCount: Int? = nil,
        markedUnread: Bool = false,
        reactionOnly: Bool = false,
        automated: Bool = false,
        windowEmpty: Bool = false,
        participants: [MessageParticipant]? = nil,
        turns: [MessageTurn] = [],
        error: ConversationInlineError? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.label = label
        self.participantCount = participantCount
        self.latestMessageId = latestMessageId
        self.unread = unread ? true : nil
        self.unreadCount = unreadCount
        self.markedUnread = markedUnread ? true : nil
        self.reactionOnly = reactionOnly ? true : nil
        self.automated = automated ? true : nil
        self.windowEmpty = windowEmpty ? true : nil
        self.participants = participants
        self.turns = turns
        self.error = error
    }
}
