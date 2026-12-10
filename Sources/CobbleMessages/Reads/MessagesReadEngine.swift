import Foundation
import SmithCore

/// Raw attachment snapshot crossing the internal Messages Engine seam.
public struct EngineAttachmentSnapshot: Sendable, Equatable {
    public let id: String
    public let type: String
    public let srcURL: String?
    public let mimeType: String?
    public let fileName: String?
    public let fileSize: Int64?
    public let isVoiceNote: Bool
    public let isLoading: Bool

    public init(
        id: String,
        type: String,
        srcURL: String? = nil,
        mimeType: String? = nil,
        fileName: String? = nil,
        fileSize: Int64? = nil,
        isVoiceNote: Bool = false,
        isLoading: Bool = false
    ) {
        self.id = id
        self.type = type
        self.srcURL = srcURL
        self.mimeType = mimeType
        self.fileName = fileName
        self.fileSize = fileSize
        self.isVoiceNote = isVoiceNote
        self.isLoading = isLoading
    }
}

/// Raw reaction snapshot crossing the internal Messages Engine seam.
public struct EngineReactionSnapshot: Sendable, Equatable {
    public let reactionKey: String
    public let participantHandle: String
    public let isEmoji: Bool

    public init(reactionKey: String, participantHandle: String, isEmoji: Bool = false) {
        self.reactionKey = reactionKey
        self.participantHandle = participantHandle
        self.isEmoji = isEmoji
    }
}

/// Raw message snapshot crossing the internal Messages Engine seam.
public struct EngineMessageSnapshot: Sendable, Equatable {
    public let id: String
    public let rowId: Int64
    public let threadId: String
    public let timestamp: Date
    public let editedTimestamp: Date?
    public let senderHandle: String
    public let isFromMe: Bool
    public let text: String?
    public let attachments: [EngineAttachmentSnapshot]
    public let reactions: [EngineReactionSnapshot]
    public let links: [MessageLinkItem]
    public let buttons: [MessageButtonItem]
    public let linkedMessageId: String?
    public let isDeleted: Bool
    public let isAction: Bool
    public let decodeError: ConversationInlineError?
    /// Messages flagged the row with a delivery error (`message.error != 0`).
    public let isErrored: Bool
    public let sendStatus: EngineSendStatus
    // SQLite's activity date can differ from the visible edit date, for example after a retraction.
    var historyChangeTimestamp: Date?
    var isRetracted: Bool {
        isDeleted || (isAction && text == "{{sender}} unsent a message")
    }

    /// Ordinary Messages and retracted Messages appear in Conversation reads; other actions stay hidden.
    var isDisplayable: Bool {
        !isAction || isRetracted
    }

    func isActive(from lower: Date?, to upper: Date?, includeChanges: Bool) -> Bool {
        let minDate = lower ?? .distantPast
        let maxDate = upper ?? .distantFuture
        if timestamp >= minDate && timestamp <= maxDate { return true }
        guard includeChanges else { return false }
        if let editedTimestamp, editedTimestamp >= minDate && editedTimestamp <= maxDate { return true }
        if let historyChangeTimestamp, historyChangeTimestamp >= minDate && historyChangeTimestamp <= maxDate {
            return true
        }
        return false
    }

    public init(
        id: String,
        rowId: Int64,
        threadId: String,
        timestamp: Date,
        editedTimestamp: Date? = nil,
        senderHandle: String,
        isFromMe: Bool,
        text: String? = nil,
        attachments: [EngineAttachmentSnapshot] = [],
        reactions: [EngineReactionSnapshot] = [],
        links: [MessageLinkItem] = [],
        buttons: [MessageButtonItem] = [],
        linkedMessageId: String? = nil,
        isDeleted: Bool = false,
        isAction: Bool = false,
        decodeError: ConversationInlineError? = nil,
        isErrored: Bool = false,
        sendStatus: EngineSendStatus = .settled
    ) {
        self.id = id
        self.rowId = rowId
        self.threadId = threadId
        self.timestamp = timestamp
        self.editedTimestamp = editedTimestamp
        self.senderHandle = senderHandle
        self.isFromMe = isFromMe
        self.text = text
        self.attachments = attachments
        self.reactions = reactions
        self.links = links
        self.buttons = buttons
        self.linkedMessageId = linkedMessageId
        self.isDeleted = isDeleted
        self.isAction = isAction
        self.decodeError = decodeError
        self.isErrored = isErrored
        self.sendStatus = sendStatus
    }
}

/// Delivery state of a Message as Beeper reports it; `indeterminate` means an outgoing row with no error flag.
public enum EngineSendStatus: Sendable, Equatable {
    case settled
    case pending
    case failed
    case indeterminate
}

/// Raw participant snapshot crossing the internal Messages Engine seam.
public struct EngineParticipantSnapshot: Sendable, Equatable {
    public let handle: String
    public let isSelf: Bool

    public init(handle: String, isSelf: Bool = false) {
        self.handle = handle
        self.isSelf = isSelf
    }
}

/// Raw conversation snapshot crossing the internal Messages Engine seam.
public struct EngineConversationSnapshot: Sendable, Equatable {
    public let id: String
    public let rowId: Int64
    public let type: String
    public let title: String?
    public internal(set) var timestamp: Date?
    public let isUnread: Bool
    public let unreadCount: Int
    public let isMarkedUnread: Bool
    public let participants: [EngineParticipantSnapshot]
    public let loadError: ConversationInlineError?
    /// Whether `chat.db` says the user sent the newest visible non-reaction Message; `nil` when unknown.
    public let lastSpeakerIsSelf: Bool?

    public init(
        id: String,
        rowId: Int64 = 0,
        type: String = "single",
        title: String? = nil,
        timestamp: Date? = nil,
        isUnread: Bool = false,
        unreadCount: Int = 0,
        isMarkedUnread: Bool = false,
        participants: [EngineParticipantSnapshot] = [],
        loadError: ConversationInlineError? = nil,
        lastSpeakerIsSelf: Bool? = nil
    ) {
        self.id = id
        self.rowId = rowId
        self.type = type
        self.title = title
        self.timestamp = timestamp
        self.isUnread = isUnread
        self.unreadCount = unreadCount
        self.isMarkedUnread = isMarkedUnread
        self.participants = participants
        self.loadError = loadError
        self.lastSpeakerIsSelf = lastSpeakerIsSelf
    }

}

/// Internal-style seam (public for SwiftPM test targets) isolating Messages reads from Beeper internals.
public protocol MessagesReadEngine: Sendable {
    func listConversations() async throws -> [EngineConversationSnapshot]
    func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot]
    func listConversationsWithWarnings() async throws -> ConversationListingResult
    func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult
    /// Activity times of Messages changed within `[since, before]`, keyed by Conversation ID and storage GUID.
    func historyChanges(since: Date, before: Date?) async throws -> [String: [String: Date]]
    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot]
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot?
    func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot]
    /// IDs of Conversations whose title equals `title` (case and surrounding whitespace ignored), before loading.
    func conversationIDs(matchingTitle title: String) async throws -> Set<String>
}

extension MessagesReadEngine {
    public func listConversationsWithWarnings() async throws -> ConversationListingResult {
        .init(conversations: try await listConversations(), warnings: [])
    }

    public func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult {
        let listing = try await listConversationsWithWarnings()
        return .init(conversations: listing.conversations.filter { conversation in
            if let timestamp = conversation.timestamp { return upper.map { timestamp <= $0 } ?? true }
            return includeUndated
        }, warnings: listing.warnings)
    }

    public func historyChanges(since: Date, before: Date? = nil) async throws -> [String: [String: Date]] { [:] }

    public func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        return try await listConversations(matchingIDs: [identifier]).first
    }

    public func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations()
    }

    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations().filter { ids.contains($0.id) }
    }

    public func conversationIDs(matchingTitle title: String) async throws -> Set<String> {
        Set(try await listConversations().filter { MessagesTargetMatching.isTitledGroup($0, title) }.map(\.id))
    }
}

public struct ConversationListingResult: Sendable {
    public let conversations: [EngineConversationSnapshot]
    public let warnings: [String]
    public let continuation: ConversationPagePosition?

    public init(
        conversations: [EngineConversationSnapshot], warnings: [String],
        continuation: ConversationPagePosition? = nil
    ) {
        self.conversations = conversations
        self.warnings = warnings
        self.continuation = continuation
    }
}

public enum ConversationPagePosition: Sendable, Equatable {
    case dated(beforeRawDate: Int64)
    case undated(beforeRowID: Int64?)
}

enum HistoryChangeMode: Sendable {
    case off
    case lookUp
    case known([String: Date])

    var isEnabled: Bool {
        if case .off = self { false } else { true }
    }
}

public struct MessageHistoryRequest: Sendable {
    public var minTimestamp: Date?
    public var maxTimestamp: Date?
    public var cursor: MessagesCursor?
    public var minTurnCount: Int?
    public var maxTurnMessages: Int?
    var requiresLastSpeaker = false
    public var minLineCount: Int?
    public var senderFilter: MessageSenderFilter?
    var historyChanges: HistoryChangeMode = .off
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
    public let limit: Int
}

public struct MessageReadWindow: Sendable {
    public let since: Date?
    public let before: Date?
    public let cursor: MessagesCursor?

    init(since: String?, before: String?, cursor: String?, now: Date) throws {
        self.since = try since.map { try MessagesTimeParser.parse($0, now: now) }
        self.before = try before.map { try MessagesTimeParser.parse($0, now: now) }
        self.cursor = try cursor.map(MessagesCursor.init(token:))
    }

    var effectiveUpperBound: Date? {
        let cursorDate = cursor.map { Date(timeIntervalSince1970: Double($0.timestampMs) / 1000) }
        switch (before, cursorDate) {
        case let (lhs?, rhs?): return min(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }

    var conversationUpperBound: Date? {
        guard let cursor else { return before }
        let tieEnd = Date(timeIntervalSince1970: (Double(cursor.timestampMs) + 1) / 1000)
        return before.map { min($0, tieEnd) } ?? tieEnd
    }

    public func contains(_ message: EngineMessageSnapshot) -> Bool {
        guard message.isActive(from: since, to: before, includeChanges: since != nil) else { return false }
        return cursor?.precedes(MessagesCursor(message: message)) ?? true
    }
}

public struct MessageSenderFilter: Sendable {
    public let fromMe: Bool?
    private let keys: Set<String>?
    private let normalize: @Sendable (String) -> String

    init(
        fromMe: Bool? = nil, handles: Set<String>? = nil,
        normalize: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.fromMe = fromMe
        self.normalize = normalize
        keys = handles.map { Set($0.map(normalize)) }
    }

    public func includes(_ message: EngineMessageSnapshot) -> Bool {
        if let fromMe, message.isFromMe != fromMe { return false }
        return keys.map { $0.contains(normalize(message.senderHandle)) } ?? true
    }
}

public struct SearchSelection: Sendable {
    public let query: String
    public let window: MessageReadWindow
    public let sender: MessageSenderFilter
    public let mediaOnly: Bool

    public func includes(_ message: EngineMessageSnapshot) -> Bool {
        !message.isAction && message.isActive(from: window.since, to: window.before, includeChanges: false)
            && (window.cursor?.precedes(MessagesCursor(message: message)) ?? true) && sender.includes(message)
            && (!mediaOnly || !message.attachments.isEmpty || message.decodeError != nil)
    }
}
