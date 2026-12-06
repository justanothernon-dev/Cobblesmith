import Foundation
import SmithCore

/// A deduplicated Conversation participant referenced by `sender` Handle from Turns and Reactions.
public struct MessageParticipant: Codable, Sendable, Equatable, Identifiable {
    public var id: String { handle }
    public let handle: String
    public let name: String?
    public let isSelf: Bool

    public init(handle: String, name: String? = nil, isSelf: Bool = false) {
        self.handle = handle
        self.name = name
        self.isSelf = isSelf
    }
}

/// A Reaction attached to a Message using its actual Unicode emoji character.
public struct MessageReactionItem: Codable, Sendable, Equatable {
    public let emoji: String
    public let sender: String

    public init(emoji: String, sender: String) {
        self.emoji = emoji
        self.sender = sender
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
    public let voiceNote: Bool
    public let loading: Bool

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
        self.voiceNote = voiceNote
        self.loading = loading
    }
}

/// A single Message inside a Turn (or standalone in search/watch output).
public struct MessageItem: Codable, Sendable, Equatable {
    public let id: String
    public let timestamp: String
    public let sender: String?
    public let text: String?
    public let attachments: [MessageAttachmentItem]
    public let reactions: [MessageReactionItem]
    public let threadRootId: String?
    public let editedAt: String?
    public let isDeleted: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case timestamp = "at"
        case sender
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
        sender: String? = nil,
        text: String? = nil,
        attachments: [MessageAttachmentItem] = [],
        reactions: [MessageReactionItem] = [],
        threadRootId: String? = nil,
        editedAt: String? = nil,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sender = sender
        self.text = text
        self.attachments = attachments
        self.reactions = reactions
        self.threadRootId = threadRootId
        self.editedAt = editedAt
        self.isDeleted = isDeleted
    }
}

/// A contiguous sequence of Messages from one sender inside a Conversation.
public struct MessageTurn: Codable, Sendable, Equatable {
    public let sender: String
    public let timestamp: String
    public let messages: [MessageItem]

    private enum CodingKeys: String, CodingKey {
        case sender
        case timestamp = "at"
        case messages
    }

    public init(sender: String, timestamp: String, messages: [MessageItem]) {
        self.sender = sender
        self.timestamp = timestamp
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
public struct ConversationReadItem: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedEmptyArrayKeys: Set<String> = ["turns"]
    public let id: String
    public let type: String
    public let title: String?
    public let unread: Bool
    public let unreadCount: Int?
    public let markedUnread: Bool
    public let reactionOnly: Bool
    public let automated: Bool
    public let windowEmpty: Bool
    public let participants: [MessageParticipant]
    public let turns: [MessageTurn]
    public let error: ConversationInlineError?

    public init(
        id: String,
        type: String,
        title: String? = nil,
        unread: Bool = false,
        unreadCount: Int? = nil,
        markedUnread: Bool = false,
        reactionOnly: Bool = false,
        automated: Bool = false,
        windowEmpty: Bool = false,
        participants: [MessageParticipant] = [],
        turns: [MessageTurn] = [],
        error: ConversationInlineError? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.unread = unread
        self.unreadCount = unreadCount
        self.markedUnread = markedUnread
        self.reactionOnly = reactionOnly
        self.automated = automated
        self.windowEmpty = windowEmpty
        self.participants = participants
        self.turns = turns
        self.error = error
    }
}

/// Result of a read command carrying envelope metadata, items, and honest exit status.
public struct MessagesReadOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable, SmithRenderablePage {
    public let meta: SmithMeta
    public let results: [Item]
    public let exitCode: SmithExitCode

    public init(
        meta: SmithMeta,
        results: [Item],
        exitCode: SmithExitCode = .success
    ) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithResponseEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
    }
}
