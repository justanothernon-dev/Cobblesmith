import Foundation
import GrannyCore

/// A single matching Message item returned by `granny messages search`.
public struct SearchHitItem: Codable, Sendable, Equatable {
    public let conversationId: String
    public let conversationTitle: String?
    public let participants: [MessageParticipant]
    public let message: MessageItem

    public init(
        conversationId: String,
        conversationTitle: String? = nil,
        participants: [MessageParticipant] = [],
        message: MessageItem
    ) {
        self.conversationId = conversationId
        self.conversationTitle = conversationTitle
        self.participants = participants
        self.message = message
    }
}

/// A Conversation summary returned by `granny messages who`.
public struct WhoConversationItem: Codable, Sendable, Equatable {
    public let id: String
    public let type: String
    public let title: String?
    public let participants: [MessageParticipant]
    public let lastMessageAt: String?
    public let unread: Bool
    public let error: ConversationInlineError?

    public init(
        id: String,
        type: String,
        title: String? = nil,
        participants: [MessageParticipant] = [],
        lastMessageAt: String? = nil,
        unread: Bool = false,
        error: ConversationInlineError? = nil
    ) {
        self.id = id
        self.type = type
        self.title = title
        self.participants = participants
        self.lastMessageAt = lastMessageAt
        self.unread = unread
        self.error = error
    }
}

/// Options controlling `granny messages thread <target>`.
public struct MessagesThreadOptions: Sendable, Equatable {
    public let target: String
    public let lines: Int?
    public let since: String?
    public let before: String?
    public let all: Bool
    public let from: String?
    public let contextSince: String?
    public let cursor: String?

    public init(
        target: String,
        lines: Int? = nil,
        since: String? = nil,
        before: String? = nil,
        all: Bool = false,
        from: String? = nil,
        contextSince: String? = nil,
        cursor: String? = nil
    ) {
        self.target = target
        self.lines = lines
        self.since = since
        self.before = before
        self.all = all
        self.from = from
        self.contextSince = contextSince
        self.cursor = cursor
    }
}

/// Options controlling `granny messages search <query>`.
public struct MessagesSearchOptions: Sendable, Equatable {
    public let query: String
    public let inTarget: String?
    public let from: String?
    public let since: String?
    public let before: String?
    public let mediaOnly: Bool
    public let limit: Int?
    public let cursor: String?

    public init(
        query: String,
        inTarget: String? = nil,
        from: String? = nil,
        since: String? = nil,
        before: String? = nil,
        mediaOnly: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil
    ) {
        self.query = query
        self.inTarget = inTarget
        self.from = from
        self.since = since
        self.before = before
        self.mediaOnly = mediaOnly
        self.limit = limit
        self.cursor = cursor
    }
}
