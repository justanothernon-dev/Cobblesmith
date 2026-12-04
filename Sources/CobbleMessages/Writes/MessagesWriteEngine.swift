import Foundation
import SmithCore

/// Outcome returned by a single low-level engine send attempt.
/// Note: Beeper's internal `PlatformAPI.sendMessage` already performs 1 retry (2 for replies) and
/// waits up to 45 s for `chat.db`, so `CobbleMessages` adds zero outer retry loop on Uncertain Writes.
public enum EngineSendOutcome: Sendable, Equatable {
    case verified(messageId: String, linkedMessageId: String? = nil)
    case uncertain(messageId: String? = nil, warning: String, detail: String)
}

/// Outcome returned by `createThread`.
public enum EngineCreateThreadOutcome: Sendable, Equatable {
    case conversation(conversationId: String, sentMessageId: String?)
    case acceptedWithoutId
}

/// Match snapshot used during group `new` settle-polling.
public struct ParticipantConversationSnapshot: Sendable, Equatable {
    public let conversationId: String
    public let latestMessageId: String?

    public init(conversationId: String, latestMessageId: String? = nil) {
        self.conversationId = conversationId
        self.latestMessageId = latestMessageId
    }
}

/// Seam isolating Beeper write calls from `CobbleMessages` write orchestration and receipt logic.
public protocol MessagesWriteEngine: Sendable {
    func sendMessage(
        conversationId: String,
        text: String?,
        filePath: String?,
        quotedMessageId: String?
    ) async throws -> EngineSendOutcome
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome
    func sendReadReceipt(conversationId: String) async throws
    func isConversationUnread(conversationId: String) async throws -> Bool
    func newestIncomingMessages(
        conversationId: String,
        afterMessageId: String
    ) async throws -> [SmithErrorMessagePreview]
    func matchingConversations(
        normalizedHandles: Set<String>
    ) async throws -> [ParticipantConversationSnapshot]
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
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool
    func markAsUnreadIfNeeded(conversationId: String) async throws
    func dispose() async throws
}

public extension MessagesWriteEngine {
    // Adapters that return a verified creation outcome can supply their own content readback.
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool { true }

    func markAsUnreadIfNeeded(conversationId: String) async throws {
        try await markAsUnread(conversationId: conversationId)
    }
}
