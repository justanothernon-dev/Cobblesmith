import CobbleMessages
import Foundation

extension MessagesWriteEngine {
    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        throw POSIXError(.ENOTSUP)
    }
    func sendReply(
        conversationId: String,
        text: String?,
        filePath: String?,
        threadRootId: String
    ) async throws -> EngineReplyOutcome { throw POSIXError(.ENOTSUP) }
    func addReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        throw POSIXError(.ENOTSUP)
    }
    func removeReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        throw POSIXError(.ENOTSUP)
    }
    func editMessage(conversationId: String, messageId: String, text: String) async throws {
        throw POSIXError(.ENOTSUP)
    }
    func undoSend(conversationId: String, messageId: String) async throws { throw POSIXError(.ENOTSUP) }
    func openConversation(conversationId: String) async throws { throw POSIXError(.ENOTSUP) }
    func markAsUnread(conversationId: String) async throws { throw POSIXError(.ENOTSUP) }
    func setMuted(conversationId: String, muted: Bool) async throws { throw POSIXError(.ENOTSUP) }
    func notifyAnyway(conversationId: String) async throws { throw POSIXError(.ENOTSUP) }
}
