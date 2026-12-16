import Foundation
import SmithCore

/// Raw attachment snapshot crossing the internal Messages Engine seam.
struct EngineAttachmentSnapshot: Sendable, Equatable {
    let id: String
    let type: String
    let srcURL: String?
    let mimeType: String?
    let fileName: String?
    let fileSize: Int64?
    let isVoiceNote: Bool
    let isLoading: Bool

    init(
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
struct EngineReactionSnapshot: Sendable, Equatable {
    let reactionKey: String
    let participantHandle: String
    let isEmoji: Bool

    init(reactionKey: String, participantHandle: String, isEmoji: Bool = false) {
        self.reactionKey = reactionKey
        self.participantHandle = participantHandle
        self.isEmoji = isEmoji
    }
}

/// Raw message snapshot crossing the internal Messages Engine seam.
struct EngineMessageSnapshot: Sendable, Equatable {
    let id: String
    let rowId: Int64
    let threadId: String
    let timestamp: Date
    let editedTimestamp: Date?
    let senderHandle: String
    let isFromMe: Bool
    let text: String?
    let attachments: [EngineAttachmentSnapshot]
    let reactions: [EngineReactionSnapshot]
    let links: [MessageLinkItem]
    let buttons: [MessageButtonItem]
    let linkedMessageId: String?
    let isDeleted: Bool
    let isAction: Bool
    /// Messages flagged the row with a delivery error (`message.error != 0`).
    let isErrored: Bool
    let sendStatus: EngineSendStatus
    // SQLite's activity date can differ from the visible edit date, for example after a retraction.
    var historyChangeTimestamp: Date?
    var isRetracted: Bool {
        isDeleted || (isAction && text == "{{sender}} unsent a message")
    }

    /// Ordinary Messages and retracted Messages appear in Conversation reads; other actions stay hidden.
    var isDisplayable: Bool {
        !isAction || isRetracted
    }

    /// Half-open `[lower, upper)`: the original date, or with `includeChanges` an edit or retraction, falls inside.
    func isActive(from lower: Date?, to upper: Date?, includeChanges: Bool) -> Bool {
        let minDate = lower ?? .distantPast
        let maxDate = upper ?? .distantFuture
        if timestamp >= minDate && timestamp < maxDate { return true }
        guard includeChanges else { return false }
        if let editedTimestamp, editedTimestamp >= minDate && editedTimestamp < maxDate { return true }
        if let historyChangeTimestamp, historyChangeTimestamp >= minDate && historyChangeTimestamp < maxDate {
            return true
        }
        return false
    }

    init(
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
        self.isErrored = isErrored
        self.sendStatus = sendStatus
    }
}

/// Delivery state of a Message as Beeper reports it; `indeterminate` means an outgoing row with no error flag.
enum EngineSendStatus: Sendable, Equatable {
    case settled
    case pending
    case failed
    case indeterminate
}

/// Raw participant snapshot crossing the internal Messages Engine seam.
struct EngineParticipantSnapshot: Sendable, Equatable {
    let handle: String
    let isSelf: Bool

    init(handle: String, isSelf: Bool = false) {
        self.handle = handle
        self.isSelf = isSelf
    }
}

/// Raw conversation snapshot crossing the internal Messages Engine seam.
struct EngineConversationSnapshot: Sendable, Equatable {
    let id: String
    let rowId: Int64
    let type: String
    let title: String?
    var timestamp: Date?
    let isUnread: Bool
    let unreadCount: Int
    let isMarkedUnread: Bool
    let participants: [EngineParticipantSnapshot]
    let loadError: ConversationInlineError?
    /// Whether `chat.db` says the user sent the newest visible non-reaction Message; `nil` when unknown.
    let lastSpeakerIsSelf: Bool?

    init(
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
protocol MessagesReadEngine: Sendable {
    func listConversations() async throws -> [EngineConversationSnapshot]
    func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot]
    func listConversationsWithWarnings() async throws -> ConversationListingResult
    func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult
    /// Activity times of Messages changed within `[since, before)`, keyed by Conversation ID and storage GUID.
    func historyChanges(since: Date, before: Date?) async throws -> [String: [String: Date]]
    /// Each Conversation's latest original Message time inside `[since, before)`, with legacy second and
    /// nanosecond dates normalized before the maximum. Used when an upper bound hides newer activity.
    func windowActivity(since: Date?, before: Date) async throws -> [ConversationActivity]
    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot]
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot?
    func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot]
    /// IDs of Conversations whose title equals `title` (case and surrounding whitespace ignored), before loading.
    func conversationIDs(matchingTitle title: String) async throws -> Set<String>
}

extension MessagesReadEngine {
    func listConversationsWithWarnings() async throws -> ConversationListingResult {
        .init(conversations: try await listConversations(), warnings: [])
    }

    func conversationPage(
        after position: ConversationPagePosition?, startingAt upper: Date?, includeUndated: Bool
    ) async throws -> ConversationListingResult {
        let listing = try await listConversationsWithWarnings()
        return .init(conversations: listing.conversations.filter { conversation in
            if let timestamp = conversation.timestamp { return upper.map { timestamp <= $0 } ?? true }
            return includeUndated
        }, warnings: listing.warnings)
    }

    func historyChanges(since: Date, before: Date? = nil) async throws -> [String: [String: Date]] { [:] }

    func windowActivity(since: Date?, before: Date) async throws -> [ConversationActivity] {
        try await listConversations().compactMap { chat in
            guard let date = chat.timestamp, date < before, date >= (since ?? .distantPast) else { return nil }
            return ConversationActivity(id: chat.id, rowId: chat.rowId, latest: date)
        }
    }

    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        return try await listConversations(matchingIDs: [identifier]).first
    }

    func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations()
    }

    func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations().filter { ids.contains($0.id) }
    }

    func conversationIDs(matchingTitle title: String) async throws -> Set<String> {
        Set(try await listConversations().filter { MessagesTargetMatching.isTitledGroup($0, title) }.map(\.id))
    }
}

/// One Conversation's latest original activity inside a bounded window.
struct ConversationActivity: Sendable, Equatable {
    let id: String
    let rowId: Int64
    let latest: Date
}

struct ConversationListingResult: Sendable {
    let conversations: [EngineConversationSnapshot]
    let warnings: [String]
    let continuation: ConversationPagePosition?

    init(
        conversations: [EngineConversationSnapshot], warnings: [String],
        continuation: ConversationPagePosition? = nil
    ) {
        self.conversations = conversations
        self.warnings = warnings
        self.continuation = continuation
    }
}

enum ConversationPagePosition: Sendable, Equatable {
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

struct MessageHistoryRequest: Sendable {
    var minTimestamp: Date?
    var maxTimestamp: Date?
    var cursor: MessagesCursor?
    /// Latest Turns the caller needs; `nil` means every Turn inside the time window.
    var minTurnCount: Int?
    /// Shared per-page Message budget; backward loading stops once it is covered.
    var maxMessages: Int = 50
    var requiresLastSpeaker = false
    var senderFilter: MessageSenderFilter?
    var historyChanges: HistoryChangeMode = .off
}

struct FastSearchHit: Sendable {
    let conversation: EngineConversationSnapshot
    let message: EngineMessageSnapshot
}

struct FastSearchResult: Sendable {
    let hits: [FastSearchHit]
    let warnings: [String]
}

struct FastSearchRequest: Sendable {
    let selection: SearchSelection
    let target: EngineConversationSnapshot?
    let limit: Int
}

struct MessageReadWindow: Sendable {
    let since: Date?
    let before: Date?
    let cursor: MessagesCursor?

    /// Resolves relative times once. `--since` is inclusive and `--before` exclusive (`[since, before)`); a
    /// date-only `--before` means the following local midnight, so the named day is included.
    init(since: String?, before: String?, cursor: String?, now: Date) throws {
        let lower = try since.map { try SmithTimeParser.parse($0, now: now) }
        let upper = try before.map { try SmithTimeParser.parseUpperBound($0, now: now) }
        if let lower, let upper, lower >= upper {
            throw SmithError(code: "usage_error", message: "--since must be earlier than --before.",
                             exitCode: .usageError)
        }
        self.since = lower
        self.before = upper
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

    func contains(_ message: EngineMessageSnapshot) -> Bool {
        guard message.isActive(from: since, to: before, includeChanges: since != nil) else { return false }
        return cursor?.precedes(MessagesCursor(message: message)) ?? true
    }
}

struct MessageSenderFilter: Sendable {
    let fromMe: Bool?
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

    func includes(_ message: EngineMessageSnapshot) -> Bool {
        if let fromMe, message.isFromMe != fromMe { return false }
        return keys.map { $0.contains(normalize(message.senderHandle)) } ?? true
    }
}

struct SearchSelection: Sendable {
    let query: String
    let window: MessageReadWindow
    let sender: MessageSenderFilter
    let mediaOnly: Bool

    func includes(_ message: EngineMessageSnapshot) -> Bool {
        !message.isAction && message.isActive(from: window.since, to: window.before, includeChanges: false)
            && (window.cursor?.precedes(MessagesCursor(message: message)) ?? true) && sender.includes(message)
            && (!mediaOnly || !message.attachments.isEmpty)
    }
}
