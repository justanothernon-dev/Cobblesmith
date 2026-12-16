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

/// Deterministic fixture write engine recording every call and serving scripted outcomes, including scripted
/// failures and non-cooperative (late, cancellation-ignoring) dispatches.
final class FixtureMessagesWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var sendOutcomes: [EngineSendOutcome]
    private var sendCallsValue: [RecordedSendCall] = []
    private let createThreadOutcome: EngineCreateThreadOutcome
    private var readStates: [String: ConversationReadObservation]
    private var unreadQueues: [String: [Bool]]
    private let readReceiptError: (any Error)?
    private var readReceiptCallsValue: [String] = []
    private let unseenByConversation: [String: [SmithErrorMessagePreview]]
    private let unseenAfterSends: Int
    private var matchingSnapshotsQueue: [[ParticipantConversationSnapshot]]
    private let sendDelayMilliseconds: Int
    private let readback: (@Sendable (String, String) throws -> String?)?
    private var createdText: String?
    private var messages: [String: EngineMessageSnapshot]
    private let memberships: [String: Set<String>]
    private let failingTargets: [String: any Error]
    private let lateTargets: [String: Duration]
    private var reactions: [String: Bool] = [:]
    private let attachmentsAfterLoad: [String: [EngineAttachmentSnapshot]]
    private var actionLogValue: [String] = []

    var sendCalls: [RecordedSendCall] { lock.withLock { sendCallsValue } }
    var readReceiptCalls: [String] { lock.withLock { readReceiptCallsValue } }
    var markUnreadCalls: [String] {
        actionLog.filter { $0.hasPrefix("markAsUnread:") }.map { String($0.dropFirst("markAsUnread:".count)) }
    }
    var actionLog: [String] { lock.withLock { actionLogValue } }
    var lastReplyRoot: String? { sendCalls.last { $0.quotedMessageId != nil }?.quotedMessageId }
    var lastReactionKey: String? {
        actionLog.last { $0.contains("Reaction:") }.map { String($0.split(separator: ":").last ?? "") }
    }

    init(
        sendOutcomes: [EngineSendOutcome] = [.verified(messageId: "sent-1")],
        createThreadOutcome: EngineCreateThreadOutcome = .acceptedWithoutId,
        unreadByConversation: [String: Bool] = [:],
        readStates: [String: ConversationReadObservation] = [:],
        unreadQueues: [String: [Bool]] = [:],
        readReceiptError: (any Error)? = nil,
        unseenByConversation: [String: [SmithErrorMessagePreview]] = [:],
        unseenAfterSends: Int = 0,
        matchingSnapshotsQueue: [[ParticipantConversationSnapshot]] = [[]],
        sendDelayMilliseconds: Int = 0,
        messages: [EngineMessageSnapshot] = [],
        memberships: [String: Set<String>] = [:],
        failingTargets: [String: any Error] = [:],
        lateTargets: [String: Duration] = [:],
        attachmentsAfterLoad: [String: [EngineAttachmentSnapshot]] = [:],
        readback: (@Sendable (String, String) throws -> String?)? = nil
    ) {
        self.sendOutcomes = sendOutcomes
        self.createThreadOutcome = createThreadOutcome
        let unread = unreadByConversation.mapValues { $0 ? ConversationReadObservation.unread : .read }
        self.readStates = readStates.merging(unread) { kept, _ in kept }
        self.unreadQueues = unreadQueues
        self.readReceiptError = readReceiptError
        self.unseenByConversation = unseenByConversation
        self.unseenAfterSends = unseenAfterSends
        self.matchingSnapshotsQueue = matchingSnapshotsQueue
        self.sendDelayMilliseconds = sendDelayMilliseconds
        self.messages = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        self.memberships = memberships
        self.failingTargets = failingTargets
        self.lateTargets = lateTargets
        self.attachmentsAfterLoad = attachmentsAfterLoad
        self.readback = readback
    }

    /// Logs one dispatched action, then waits non-cooperatively (ignoring cancellation) and fails if scripted.
    private func act(_ entry: String, conversationId: String) async throws {
        lock.withLock { actionLogValue.append(entry) }
        if let delay = lateTargets[conversationId] {
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(delay / .milliseconds(1)))) {
                    resume.resume()
                }
            }
        }
        if let error = failingTargets[conversationId] { throw error }
    }

    func sendMessage(
        conversationId: String, text: String?, filePath: String?, quotedMessageId: String?
    ) async throws -> EngineSendOutcome {
        let delay = lock.withLock { () -> Int in
            sendCallsValue.append(.init(conversationId: conversationId, text: text, filePath: filePath,
                                        quotedMessageId: quotedMessageId))
            return sendDelayMilliseconds
        }
        if let quotedMessageId { try await act("sendReply:\(conversationId):\(quotedMessageId)", conversationId: "") }
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        let outcome = lock.withLock {
            sendOutcomes.count > 1 ? sendOutcomes.removeFirst() : sendOutcomes.first ?? .verified(messageId: "sent")
        }
        // A scripted plain verification of a reply lands on the requested Thread Root.
        if case let .verified(messageId, nil) = outcome, let quotedMessageId {
            return .verified(messageId: messageId, linkedMessageId: quotedMessageId)
        }
        return outcome
    }

    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        lock.withLock {
            createdText = text
            return createThreadOutcome
        }
    }

    func sendReadReceipt(conversationId: String) async throws {
        lock.withLock { readReceiptCallsValue.append(conversationId) }
        try await act("sendReadReceipt:\(conversationId)", conversationId: conversationId)
        if let readReceiptError { throw readReceiptError }
        lock.withLock { readStates[conversationId] = .read }
    }

    func readObservation(conversationId: String) async throws -> ConversationReadObservation {
        lock.withLock {
            if var queue = unreadQueues[conversationId], !queue.isEmpty {
                let next = queue.removeFirst()
                unreadQueues[conversationId] = queue.isEmpty ? [next] : queue
                return next ? .unread : .read
            }
            return readStates[conversationId] ?? .read
        }
    }

    func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [SmithErrorMessagePreview] {
        // New incoming Messages appear only once `unseenAfterSends` items have been sent.
        lock.withLock { sendCallsValue.count >= unseenAfterSends ? unseenByConversation[conversationId] ?? [] : [] }
    }

    func matchingConversations(normalizedHandles: Set<String>) async throws -> [ParticipantConversationSnapshot] {
        lock.withLock {
            matchingSnapshotsQueue.count > 1 ? matchingSnapshotsQueue.removeFirst() : matchingSnapshotsQueue.first ?? []
        }
    }

    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool {
        guard let readback else { return lock.withLock { createdText == expectedText } }
        return try readback(conversationId, messageId) == expectedText
    }

    func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        lock.withLock { messages[messageId].flatMap { $0.threadId == conversationId ? $0 : nil } }
    }

    func conversationIds(containingMessage messageId: String) async throws -> Set<String> {
        lock.withLock { memberships[messageId] ?? messages[messageId].map { [$0.threadId] } ?? [] }
    }

    func setReaction(
        conversationId: String, messageId: String, reactionKey: String, active: Bool
    ) async throws -> EngineReactionOutcome {
        let slot = "\(messageId)|\(reactionKey)"
        if lock.withLock({ (reactions[slot] ?? false) == active }) { return .alreadySatisfied }
        let verb = active ? "addReaction" : "removeReaction"
        try await act("\(verb):\(conversationId):\(messageId):\(reactionKey)", conversationId: conversationId)
        lock.withLock { reactions[slot] = active }
        return .applied
    }

    func editMessage(conversationId: String, messageId: String, text: String) async throws {
        try await act("edit:\(conversationId):\(messageId)", conversationId: conversationId)
    }

    func unsend(conversationId: String, messageId: String) async throws {
        try await act("unsend:\(conversationId):\(messageId)", conversationId: conversationId)
    }

    func markAsUnread(conversationId: String) async throws {
        try await act("markAsUnread:\(conversationId)", conversationId: conversationId)
        lock.withLock { readStates[conversationId] = .unread }
    }

    func setMuted(conversationId: String, muted: Bool) async throws {
        try await act("\(muted ? "mute" : "unmute"):\(conversationId)", conversationId: conversationId)
    }

    func loadAttachment(conversationId: String, messageId: String) async throws {
        try await act("loadAttachment:\(conversationId):\(messageId)", conversationId: conversationId)
        lock.withLock {
            guard let loaded = attachmentsAfterLoad[messageId], let message = messages[messageId] else { return }
            messages[messageId] = .init(id: message.id, rowId: message.rowId, threadId: message.threadId,
                                        timestamp: message.timestamp, senderHandle: message.senderHandle,
                                        isFromMe: message.isFromMe, attachments: loaded)
        }
    }
}
