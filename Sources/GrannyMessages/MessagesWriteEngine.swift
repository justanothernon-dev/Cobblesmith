import Foundation
import GrannyCore

/// Outcome returned by a single low-level engine send attempt.
/// Note: Beeper's internal `PlatformAPI.sendMessage` already performs 1 retry (2 for replies) and
/// waits up to 45 s for `chat.db`, so `GrannyMessages` adds zero outer retry loop on Uncertain Writes.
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

/// Seam isolating Beeper write calls from `GrannyMessages` write orchestration and receipt logic.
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
    ) async throws -> [GrannyErrorMessagePreview]
    func matchingConversations(
        normalizedHandles: Set<String>
    ) async throws -> [ParticipantConversationSnapshot]
    func dispose() async throws
}

/// Recorded low-level send call captured by `FixtureMessagesWriteEngine`.
public struct RecordedSendCall: Sendable, Equatable {
    public let conversationId: String
    public let text: String?
    public let filePath: String?
    public let quotedMessageId: String?

    public init(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?) {
        self.conversationId = conversationId
        self.text = text
        self.filePath = filePath
        self.quotedMessageId = quotedMessageId
    }
}

/// Deterministic fixture write engine recording every call and serving scripted outcomes.
public final class FixtureMessagesWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var sendOutcomes: [EngineSendOutcome]
    private var sendCallsValue: [RecordedSendCall] = []
    private var createThreadOutcome: EngineCreateThreadOutcome
    private var unreadByConversation: [String: Bool]
    private var readReceiptError: (any Error)?
    private var readReceiptCallsValue: [String] = []
    private var unseenByConversation: [String: [GrannyErrorMessagePreview]]
    private var matchingSnapshotsQueue: [[ParticipantConversationSnapshot]]
    private var disposeCountValue = 0
    private var sendDelayMilliseconds: Int

    public var sendCalls: [RecordedSendCall] { lock.withLock { sendCallsValue } }
    public var readReceiptCalls: [String] { lock.withLock { readReceiptCallsValue } }
    public var disposeCount: Int { lock.withLock { disposeCountValue } }

    public init(
        sendOutcomes: [EngineSendOutcome] = [.verified(messageId: "sent-1")],
        createThreadOutcome: EngineCreateThreadOutcome = .acceptedWithoutId,
        unreadByConversation: [String: Bool] = [:],
        readReceiptError: (any Error)? = nil,
        unseenByConversation: [String: [GrannyErrorMessagePreview]] = [:],
        matchingSnapshotsQueue: [[ParticipantConversationSnapshot]] = [[]],
        sendDelayMilliseconds: Int = 0
    ) {
        self.sendOutcomes = sendOutcomes
        self.createThreadOutcome = createThreadOutcome
        self.unreadByConversation = unreadByConversation
        self.readReceiptError = readReceiptError
        self.unseenByConversation = unseenByConversation
        self.matchingSnapshotsQueue = matchingSnapshotsQueue
        self.sendDelayMilliseconds = sendDelayMilliseconds
    }

    public func sendMessage(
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

    public func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        _ = (handles, text)
        return lock.withLock { createThreadOutcome }
    }

    public func sendReadReceipt(conversationId: String) async throws {
        try lock.withLock {
            readReceiptCallsValue.append(conversationId)
            if let error = readReceiptError {
                throw error
            }
            unreadByConversation[conversationId] = false
        }
    }

    public func isConversationUnread(conversationId: String) async throws -> Bool {
        lock.withLock { unreadByConversation[conversationId] ?? false }
    }

    public func newestIncomingMessages(
        conversationId: String,
        afterMessageId: String
    ) async throws -> [GrannyErrorMessagePreview] {
        _ = afterMessageId
        return lock.withLock { unseenByConversation[conversationId] ?? [] }
    }

    public func matchingConversations(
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

    public func dispose() async throws {
        lock.withLock { disposeCountValue += 1 }
    }
}
