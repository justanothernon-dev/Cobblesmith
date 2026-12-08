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
    public let linkedMessageId: String?
    public let isDeleted: Bool
    public let isAction: Bool
    public let decodeError: ConversationInlineError?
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
        linkedMessageId: String? = nil,
        isDeleted: Bool = false,
        isAction: Bool = false,
        decodeError: ConversationInlineError? = nil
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
        self.linkedMessageId = linkedMessageId
        self.isDeleted = isDeleted
        self.isAction = isAction
        self.decodeError = decodeError
    }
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
    public let lastActivityIsReactionOnly: Bool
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
        lastActivityIsReactionOnly: Bool = false,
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
        self.lastActivityIsReactionOnly = lastActivityIsReactionOnly
        self.participants = participants
        self.loadError = loadError
        self.lastSpeakerIsSelf = lastSpeakerIsSelf
    }

    func withActivityTimestamp(_ activityDate: Date?) -> EngineConversationSnapshot {
        guard let activityDate, activityDate > (timestamp ?? .distantPast) else { return self }
        var copy = self
        copy.timestamp = activityDate
        return copy
    }
}

/// Outcome of resolving a local filesystem path for an attachment.
public struct AttachmentPathResolution: Sendable, Equatable {
    public let path: String?
    public let loading: Bool

    public init(path: String? = nil, loading: Bool = false) {
        self.path = path
        self.loading = loading
    }
}

/// Internal-style seam (public for SwiftPM test targets) isolating Messages reads from Beeper internals.
public protocol MessagesReadEngine: Sendable {
    func listConversations() async throws -> [EngineConversationSnapshot]
    func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot]
    func listConversationsWithWarnings() async throws -> ConversationListingResult
    /// Activity times of Messages changed within `[since, before]`, keyed by Conversation ID and storage GUID.
    func historyChanges(since: Date, before: Date?) async throws -> [String: [String: Date]]
    func listMessages(conversationId: String, request: MessageHistoryRequest) async throws -> [EngineMessageSnapshot]
    func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult?
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot?
    func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot]
    /// Group Conversations whose real title equals `title` (case and surrounding whitespace ignored).
    func conversations(matchingTitle title: String) async throws -> [EngineConversationSnapshot]
    func storageGuid(for message: EngineMessageSnapshot) -> String
    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot]
    func resolveAttachmentPath(
        attachmentId: String,
        srcURL: String?
    ) throws -> AttachmentPathResolution
}

extension MessagesReadEngine {
    public func listConversationsWithWarnings() async throws -> ConversationListingResult {
        .init(conversations: try await listConversations(), warnings: [])
    }

    public func listMessages(conversationId: String, request: MessageHistoryRequest) async throws
        -> [EngineMessageSnapshot] {
        try await listMessages(conversationId: conversationId)
    }

    public func historyChanges(since: Date, before: Date? = nil) async throws -> [String: [String: Date]] { [:] }

    public func fastSearch(_ request: FastSearchRequest) async throws -> FastSearchResult? { nil }

    public func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        guard identifier.contains(";") else { return nil }
        return try await listConversations(matchingIDs: [identifier]).first
    }

    public func conversations(matchingHandles handles: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations()
    }

    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations().filter { ids.contains($0.id) }
    }

    public func conversations(matchingTitle title: String) async throws -> [EngineConversationSnapshot] {
        try await listConversations().filter { MessagesTargetMatching.isTitledGroup($0, title) }
    }

    public func storageGuid(for message: EngineMessageSnapshot) -> String {
        message.id
    }
}
