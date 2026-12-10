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
    public let reactionsOmitted: Bool?
    public let contactsAccess: String?

    public init(reactionsOmitted: Bool? = nil, contactsAccess: String? = nil) {
        self.reactionsOmitted = reactionsOmitted == true ? true : nil
        self.contactsAccess = contactsAccess == "granted" ? nil : contactsAccess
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
    public let links: [MessageLinkItem]?
    public let buttons: [MessageButtonItem]?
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
        case links
        case buttons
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
        links: [MessageLinkItem] = [],
        buttons: [MessageButtonItem] = [],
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
        self.links = links.isEmpty ? nil : links
        self.buttons = buttons.isEmpty ? nil : buttons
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
    public let participants: [MessageParticipant]?
    public let truncated: Bool?
    public let olderCursor: String?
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
        participants: [MessageParticipant]? = nil,
        olderCursor: String? = nil,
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
        self.participants = participants
        self.truncated = olderCursor == nil ? nil : true
        self.olderCursor = olderCursor
        self.turns = turns
        self.error = error
    }
}

/// A web link attached to a Message.
public struct MessageLinkItem: Codable, Sendable, Equatable {
    public let url: String
    public let title: String?

    public init(url: String, title: String? = nil) {
        self.url = url
        self.title = title
    }
}

/// An HTTP or HTTPS action on a Message card.
public struct MessageButtonItem: Codable, Sendable, Equatable {
    public let label: String
    public let url: String

    public init(label: String, url: String) {
        self.label = label
        self.url = url
    }
}

/// A single matching Message item returned by `cobble messages search`.
public struct SearchHitItem: Codable, Sendable, Equatable {
    public let conversationId: String
    public let conversationTitle: String?
    public let participants: [MessageParticipant]?
    public let message: MessageItem

    public init(
        conversationId: String,
        conversationTitle: String? = nil,
        participants: [MessageParticipant]? = nil,
        message: MessageItem
    ) {
        self.conversationId = conversationId
        self.conversationTitle = conversationTitle
        self.participants = participants
        self.message = message
    }
}

/// A Conversation summary returned by `cobble messages who`.
public struct WhoConversationItem: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let title: String?
    public let label: String?
    public let participantCount: Int
    public let participants: [MessageParticipant]?
    public let lastMessageAt: String?
    public let unread: Bool?
    public let error: ConversationInlineError?

    public init(
        id: String,
        type: String,
        title: String? = nil,
        label: String? = nil,
        participantCount: Int = 0,
        participants: [MessageParticipant]? = nil,
        lastMessageAt: String? = nil,
        unread: Bool = false,
        error: ConversationInlineError? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.label = label
        self.participantCount = participantCount
        self.participants = participants
        self.lastMessageAt = lastMessageAt
        self.unread = unread ? true : nil
        self.error = error
    }
}

/// Options controlling `cobble messages thread <target>`.
public struct MessagesThreadOptions: Sendable, Equatable {
    public let target: String
    public let lines: Int?
    public let maxTurnMessages: Int?
    public let since: String?
    public let before: String?
    public let all: Bool
    public let from: String?
    public let cursor: String?
    public let view: OutputView

    public init(
        target: String,
        lines: Int? = nil,
        maxTurnMessages: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        all: Bool = false,
        from: String? = nil,
        cursor: String? = nil,
        view: OutputView = .full
    ) {
        self.target = target
        self.lines = lines
        self.maxTurnMessages = maxTurnMessages
        self.since = since
        self.before = before
        self.all = all
        self.from = from
        self.cursor = cursor
        self.view = view
    }
}

/// Options controlling `cobble messages search <query>`.
public struct MessagesSearchOptions: Sendable, Equatable {
    public let query: String
    public let inTarget: String?
    public let from: String?
    public let since: String?
    public let before: String?
    public let mediaOnly: Bool
    public let limit: Int?
    public let cursor: String?
    public let view: OutputView

    public init(
        query: String,
        inTarget: String? = nil,
        from: String? = nil,
        since: String? = nil,
        before: String? = nil,
        mediaOnly: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil,
        view: OutputView = .summary
    ) {
        self.query = query
        self.inTarget = inTarget
        self.from = from
        self.since = since
        self.before = before
        self.mediaOnly = mediaOnly
        self.limit = limit
        self.cursor = cursor
        self.view = view
    }
}
