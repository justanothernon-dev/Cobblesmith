import Foundation
import SmithCore
@testable import CobbleMessages

/// Recorded low-level send call captured by `FixtureMessagesWriteEngine`.
struct RecordedSendCall: Sendable, Equatable {
    let conversationId: String
    let text: String?
    let filePath: String?
    let quotedMessageId: String?

}

/// Deterministic fixture write engine recording every call and serving scripted outcomes.
final class FixtureMessagesWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var sendOutcomes: [EngineSendOutcome]
    private var sendCallsValue: [RecordedSendCall] = []
    private var createThreadOutcome: EngineCreateThreadOutcome
    private var unreadByConversation: [String: Bool]
    private var readReceiptError: (any Error)?
    private var readReceiptCallsValue: [String] = []
    private var unseenByConversation: [String: [SmithErrorMessagePreview]]
    private var matchingSnapshotsQueue: [[ParticipantConversationSnapshot]]
    private var disposeCountValue = 0
    private var sendDelayMilliseconds: Int

    private var markUnreadCallsValue: [String] = []
    var markUnreadCalls: [String] { lock.withLock { markUnreadCallsValue } }

    private let readback: (@Sendable (String, String) throws -> String?)?
    private var createdText: String?

    var sendCalls: [RecordedSendCall] { lock.withLock { sendCallsValue } }
    var readReceiptCalls: [String] { lock.withLock { readReceiptCallsValue } }
    var disposeCount: Int { lock.withLock { disposeCountValue } }

    init(
        sendOutcomes: [EngineSendOutcome] = [.verified(messageId: "sent-1")],
        createThreadOutcome: EngineCreateThreadOutcome = .acceptedWithoutId,
        unreadByConversation: [String: Bool] = [:],
        readReceiptError: (any Error)? = nil,
        unseenByConversation: [String: [SmithErrorMessagePreview]] = [:],
        matchingSnapshotsQueue: [[ParticipantConversationSnapshot]] = [[]],
        sendDelayMilliseconds: Int = 0,
        readback: (@Sendable (String, String) throws -> String?)? = nil
    ) {
        self.readback = readback
        self.sendOutcomes = sendOutcomes
        self.createThreadOutcome = createThreadOutcome
        self.unreadByConversation = unreadByConversation
        self.readReceiptError = readReceiptError
        self.unseenByConversation = unseenByConversation
        self.matchingSnapshotsQueue = matchingSnapshotsQueue
        self.sendDelayMilliseconds = sendDelayMilliseconds
    }

    func sendMessage(
        conversationId: String,
        text: String?,
        filePath: String?,
        quotedMessageId: String?
    ) async throws -> EngineSendOutcome {
        let delay = lock.withLock { () -> Int in
            sendCallsValue.append(RecordedSendCall(
                conversationId: conversationId,
                text: text,
                filePath: filePath,
                quotedMessageId: quotedMessageId
            ))
            return sendDelayMilliseconds
        }
        if delay > 0 {
            try await Task.sleep(for: .milliseconds(delay))
        }
        return lock.withLock {
            if sendOutcomes.count > 1 {
                return sendOutcomes.removeFirst()
            }
            return sendOutcomes.first ?? .verified(messageId: "sent-default")
        }
    }

    func markAsUnread(conversationId: String) async throws {
        lock.withLock {
            markUnreadCallsValue.append(conversationId)
            unreadByConversation[conversationId] = true
        }
    }

    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        lock.withLock {
            createdText = text
            return createThreadOutcome
        }
    }

    func sendReadReceipt(conversationId: String) async throws {
        try lock.withLock {
            readReceiptCallsValue.append(conversationId)
            if let error = readReceiptError {
                throw error
            }
            unreadByConversation[conversationId] = false
        }
    }

    func isConversationUnread(conversationId: String) async throws -> Bool {
        lock.withLock { unreadByConversation[conversationId] ?? false }
    }

    func newestIncomingMessages(
        conversationId: String,
        afterMessageId: String
    ) async throws -> [SmithErrorMessagePreview] {
        _ = afterMessageId
        return lock.withLock { unseenByConversation[conversationId] ?? [] }
    }

    func matchingConversations(
        normalizedHandles: Set<String>
    ) async throws -> [ParticipantConversationSnapshot] {
        _ = normalizedHandles
        return lock.withLock {
            if matchingSnapshotsQueue.count > 1 {
                return matchingSnapshotsQueue.removeFirst()
            }
            return matchingSnapshotsQueue.first ?? []
        }
    }

    func dispose() async throws {
        lock.withLock { disposeCountValue += 1 }
    }
}

extension FixtureMessagesWriteEngine {
    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool {
        guard let readback else { return lock.withLock { createdText == expectedText } }
        return try readback(conversationId, messageId) == expectedText
    }
}
