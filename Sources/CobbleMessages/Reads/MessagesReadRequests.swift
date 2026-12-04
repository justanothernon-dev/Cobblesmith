import Foundation

public struct ConversationListingResult: Sendable {
    public let conversations: [EngineConversationSnapshot]
    public let warnings: [String]

    public init(conversations: [EngineConversationSnapshot], warnings: [String]) {
        self.conversations = conversations
        self.warnings = warnings
    }
}

public struct MessageHistoryRequest: Sendable {
    public var minTimestamp: Date?
    public var maxTimestamp: Date?
    public var cursor: MessagesCursor?
    public var minTurnCount: Int?
    public var minLineCount: Int?
    public var senderFilter: MessageSenderFilter?
}

public struct FastSearchHit: Sendable {
    public let conversation: EngineConversationSnapshot
    public let message: EngineMessageSnapshot

    public init(conversation: EngineConversationSnapshot, message: EngineMessageSnapshot) {
        self.conversation = conversation
        self.message = message
    }
}

public struct FastSearchResult: Sendable {
    public let hits: [FastSearchHit]
    public let warnings: [String]

    public init(hits: [FastSearchHit], warnings: [String]) {
        self.hits = hits
        self.warnings = warnings
    }
}

public struct FastSearchRequest: Sendable {
    public let selection: SearchSelection
    public let target: EngineConversationSnapshot?
    public let filter: IndexedSearchFilter
    public let limit: Int
}
