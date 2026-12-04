import Foundation
import SmithCore

/// Outcome returned by a reply dispatch, including any `reportErrorMessage` captured from `PlatformAPI`.
public struct EngineReplyOutcome: Sendable, Equatable {
    public let confirmed: Bool
    public let messageId: String?
    public let linkedMessageId: String?
    public let reportedErrorMessage: String?

    public init(
        confirmed: Bool,
        messageId: String? = nil,
        linkedMessageId: String? = nil,
        reportedErrorMessage: String? = nil
    ) {
        self.confirmed = confirmed
        self.messageId = messageId
        self.linkedMessageId = linkedMessageId
        self.reportedErrorMessage = reportedErrorMessage
    }
}

/// Extended write seam covering `reply`, `react`/`unreact`, `edit`, `undo-send`, status updates, and `notify-anyway`.
public protocol MessagesAdvancedWriteEngine: MessagesWriteEngine {
    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot?
    func sendReply(
        conversationId: String,
        text: String?,
        filePath: String?,
        threadRootId: String
    ) async throws -> EngineReplyOutcome
    func addReaction(conversationId: String, messageId: String, reactionKey: String) async throws
    func removeReaction(conversationId: String, messageId: String, reactionKey: String) async throws
    func editMessage(conversationId: String, messageId: String, text: String) async throws
    func undoSend(conversationId: String, messageId: String) async throws
    func openConversation(conversationId: String) async throws
    func markAsUnread(conversationId: String) async throws
    func setMuted(conversationId: String, muted: Bool) async throws
    func notifyAnyway(conversationId: String) async throws
}
