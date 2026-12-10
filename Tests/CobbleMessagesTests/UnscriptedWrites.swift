@testable import CobbleMessages
import Foundation

/// Defaults for minimal test engines that script only sends: every other write is unsupported.
extension MessagesWriteEngine {
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool {
        throw POSIXError(.ENOTSUP)
    }
    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        throw POSIXError(.ENOTSUP)
    }
    func conversationIds(containingMessage messageId: String) async throws -> Set<String> {
        throw POSIXError(.ENOTSUP)
    }
    func setReaction(
        conversationId: String, messageId: String, reactionKey: String, active: Bool
    ) async throws -> EngineReactionOutcome { throw POSIXError(.ENOTSUP) }
    func editMessage(conversationId: String, messageId: String, text: String) async throws {
        throw POSIXError(.ENOTSUP)
    }
    func undoSend(conversationId: String, messageId: String) async throws { throw POSIXError(.ENOTSUP) }
    func markAsUnread(conversationId: String) async throws { throw POSIXError(.ENOTSUP) }
    func setMuted(conversationId: String, muted: Bool) async throws { throw POSIXError(.ENOTSUP) }
    func notifyAnyway(conversationId: String) async throws { throw POSIXError(.ENOTSUP) }
    func loadAttachment(conversationId: String, messageId: String) async throws { throw POSIXError(.ENOTSUP) }
}
