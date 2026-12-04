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
    func dispose() async throws
}
