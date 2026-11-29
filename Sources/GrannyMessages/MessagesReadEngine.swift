import Foundation
import GrannyCore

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
    public let timestamp: Date?
    public let isUnread: Bool
    public let unreadCount: Int
    public let isMarkedUnread: Bool
    public let lastActivityIsReactionOnly: Bool
    public let participants: [EngineParticipantSnapshot]
    public let loadError: ConversationInlineError?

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
        loadError: ConversationInlineError? = nil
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
    func storageGuid(for message: EngineMessageSnapshot) -> String
    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot]
    func resolveAttachmentPath(
        attachmentId: String,
        srcURL: String?
    ) throws -> AttachmentPathResolution
}

extension MessagesReadEngine {
    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        try await listConversations().filter { ids.contains($0.id) }
    }

    public func storageGuid(for message: EngineMessageSnapshot) -> String {
        message.id
    }
}

/// Deterministic in-memory MessagesReadEngine adapter for invented fixture testing.
public final class FixtureMessagesReadEngine: MessagesReadEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var conversationsValue: [EngineConversationSnapshot]
    private var messagesByConversationValue: [String: [EngineMessageSnapshot]]
    private var attachmentResolutionsValue: [String: AttachmentPathResolution]
    private var conversationErrorsValue: [String: ConversationInlineError]

    public init(
        conversations: [EngineConversationSnapshot] = [],
        messagesByConversation: [String: [EngineMessageSnapshot]] = [:],
        attachmentResolutions: [String: AttachmentPathResolution] = [:],
        conversationErrors: [String: ConversationInlineError] = [:]
    ) {
        self.conversationsValue = conversations
        self.messagesByConversationValue = messagesByConversation
        self.attachmentResolutionsValue = attachmentResolutions
        self.conversationErrorsValue = conversationErrors
    }

    public func listConversations() async throws -> [EngineConversationSnapshot] {
        lock.withLock { conversationsValue }
    }

    public func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        try lock.withLock {
            if let error = conversationErrorsValue[conversationId] {
                throw GrannyError(
                    code: error.code,
                    message: error.message,
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            return messagesByConversationValue[conversationId] ?? []
        }
    }

    public func resolveAttachmentPath(
        attachmentId: String,
        srcURL: String?
    ) throws -> AttachmentPathResolution {
        lock.withLock {
            if let explicit = attachmentResolutionsValue[attachmentId] {
                return explicit
            }
            if let srcURL, let url = URL(string: srcURL), url.isFileURL {
                return AttachmentPathResolution(path: url.path, loading: false)
            }
            return AttachmentPathResolution(path: nil, loading: false)
        }
    }
}
