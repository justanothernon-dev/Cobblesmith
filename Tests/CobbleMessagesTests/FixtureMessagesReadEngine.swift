import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic in-memory MessagesReadEngine adapter for invented fixture testing.
final class FixtureMessagesReadEngine: MessagesReadEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var conversationsValue: [EngineConversationSnapshot]
    private var messagesByConversationValue: [String: [EngineMessageSnapshot]]
    private var attachmentResolutionsValue: [String: AttachmentPathResolution]
    private var conversationErrorsValue: [String: ConversationInlineError]

    init(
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

    func listConversations() async throws -> [EngineConversationSnapshot] {
        lock.withLock { conversationsValue }
    }

    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        try lock.withLock {
            if let error = conversationErrorsValue[conversationId] {
                throw SmithError(
                    code: error.code,
                    message: error.message,
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            return messagesByConversationValue[conversationId] ?? []
        }
    }

    func resolveAttachmentPath(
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
