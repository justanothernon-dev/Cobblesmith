import Foundation
import SmithCore

/// Outcome of one `sendMessage` dispatch after the adapter's post-send identity verification.
/// Beeper's `PlatformAPI.sendMessage` already retries once and waits for `chat.db`, so `CobbleMessages` adds
/// zero outer retry loop on Uncertain Writes.
enum EngineSendOutcome: Sendable, Equatable {
    case verified(messageId: String, linkedMessageId: String? = nil)
    case uncertain(messageId: String? = nil, warning: String, detail: String)
}

/// Outcome returned by `createThread`.
enum EngineCreateThreadOutcome: Sendable, Equatable {
    case conversation(conversationId: String, sentMessageId: String?)
    case acceptedWithoutId
}

/// A Conversation whose full participant set equals the requested Handles, with its newest outgoing Message.
struct ParticipantConversationSnapshot: Sendable, Equatable {
    let conversationId: String
    let latestMessageId: String?
    let isDirect: Bool

    init(conversationId: String, latestMessageId: String? = nil, isDirect: Bool = true) {
        self.conversationId = conversationId
        self.latestMessageId = latestMessageId
        self.isDirect = isDirect
    }
}

/// Whether a reaction write changed `chat.db`: `alreadySatisfied` means the latest self row already matched.
enum EngineReactionOutcome: Sendable, Equatable {
    case applied
    case alreadySatisfied
}

/// Seam isolating Beeper write calls from `MessagesWriteService` orchestration and receipt logic.
/// A `SmithError` with exit `4` means the call stopped before dispatch; any other error means it may have
/// reached Messages and the write is uncertain.
protocol MessagesWriteEngine: Sendable {
    /// Sends one text or one file (a reply when `quotedMessageId` names the Thread Root) and verifies it.
    func sendMessage(
        conversationId: String,
        text: String?,
        filePath: String?,
        quotedMessageId: String?
    ) async throws -> EngineSendOutcome
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome
    func sendReadReceipt(conversationId: String) async throws
    func readObservation(conversationId: String) async throws -> ConversationReadObservation
    func newestIncomingMessages(
        conversationId: String,
        afterMessageId: String
    ) async throws -> [SmithErrorMessagePreview]
    func matchingConversations(
        normalizedHandles: Set<String>
    ) async throws -> [ParticipantConversationSnapshot]
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool
    /// The exact part, only when `chat_message_join` positively places its Message in `conversationId`.
    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot?
    /// Every Conversation `chat_message_join` places the Message in; GUID-only SDK calls resolve the first.
    func conversationIds(containingMessage messageId: String) async throws -> Set<String>
    /// Adds (`active`) or removes one reaction and proves the result against `chat.db`.
    func setReaction(
        conversationId: String, messageId: String, reactionKey: String, active: Bool
    ) async throws -> EngineReactionOutcome
    func editMessage(conversationId: String, messageId: String, text: String) async throws
    func undoSend(conversationId: String, messageId: String) async throws
    func markAsUnread(conversationId: String) async throws
    func setMuted(conversationId: String, muted: Bool) async throws
    func notifyAnyway(conversationId: String) async throws
    /// Clicks the offloaded attachment cell of one Message part so Messages downloads it.
    func loadAttachment(conversationId: String, messageId: String) async throws
}
