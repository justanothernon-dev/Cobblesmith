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

/// Deterministic fixture engine for Wave C advanced write acceptance and unit tests.
public final class FixtureMessagesAdvancedWriteEngine: MessagesAdvancedWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private let base: FixtureMessagesWriteEngine
    private var messages: [String: EngineMessageSnapshot]
    private var replyOutcome: EngineReplyOutcome
    private var unreadQueues: [String: [Bool]]
    private var failingTargets: [String: SmithError]
    private let stalledTargets: Set<String>
    private let lateReadReceiptTargets: [String: Duration]
    private var actionLogValue: [String] = []
    private var lastReplyRootValue: String?
    private var lastReactionKeyValue: String?

    public var actionLog: [String] { lock.withLock { actionLogValue } }
    public var lastReplyRoot: String? { lock.withLock { lastReplyRootValue } }
    public var lastReactionKey: String? { lock.withLock { lastReactionKeyValue } }

    public init(
        base: FixtureMessagesWriteEngine = FixtureMessagesWriteEngine(),
        messages: [EngineMessageSnapshot] = [],
        replyOutcome: EngineReplyOutcome = EngineReplyOutcome(confirmed: true, messageId: "reply-1"),
        unreadQueues: [String: [Bool]] = [:],
        failingTargets: [String: SmithError] = [:],
        stalledTargets: Set<String> = [],
        lateReadReceiptTargets: [String: Duration] = [:]
    ) {
        self.base = base
        self.messages = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        self.replyOutcome = replyOutcome
        self.unreadQueues = unreadQueues
        self.failingTargets = failingTargets
        self.stalledTargets = stalledTargets
        self.lateReadReceiptTargets = lateReadReceiptTargets
    }

    public func setReplyOutcome(_ outcome: EngineReplyOutcome) {
        lock.withLock { replyOutcome = outcome }
    }

    public func sendMessage(
        conversationId: String,
        text: String?,
        filePath: String?,
        quotedMessageId: String?
    ) async throws -> EngineSendOutcome {
        try await base.sendMessage(
            conversationId: conversationId,
            text: text,
            filePath: filePath,
            quotedMessageId: quotedMessageId
        )
    }

    public func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        try await base.createThread(handles: handles, text: text)
    }

    public func sendReadReceipt(conversationId: String) async throws {
        try lock.withLock {
            actionLogValue.append("sendReadReceipt:\(conversationId)")
            if let err = failingTargets[conversationId] { throw err }
        }
        if let delay = lateReadReceiptTargets[conversationId] {
            // Ignores cancellation and returns late, like an SDK call that cannot be interrupted.
            await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(delay / .milliseconds(1)))) {
                    resume.resume()
                }
            }
        }
        try await base.sendReadReceipt(conversationId: conversationId)
    }

    public func isConversationUnread(conversationId: String) async throws -> Bool {
        let queued: Bool? = lock.withLock {
            guard var list = unreadQueues[conversationId], !list.isEmpty else { return nil }
            let next = list.removeFirst()
            if !list.isEmpty { unreadQueues[conversationId] = list } else { unreadQueues[conversationId] = [next] }
            return next
        }
        if let queued { return queued }
        return try await base.isConversationUnread(conversationId: conversationId)
    }

    public func newestIncomingMessages(
        conversationId: String,
        afterMessageId: String
    ) async throws -> [SmithErrorMessagePreview] {
        try await base.newestIncomingMessages(conversationId: conversationId, afterMessageId: afterMessageId)
    }

    public func matchingConversations(
        normalizedHandles: Set<String>
    ) async throws -> [ParticipantConversationSnapshot] {
        try await base.matchingConversations(normalizedHandles: normalizedHandles)
    }

    public func dispose() async throws { try await base.dispose() }

    public func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        _ = conversationId
        return lock.withLock { messages[messageId] }
    }

    public func sendReply(
        conversationId: String,
        text: String?,
        filePath: String?,
        threadRootId: String
    ) async throws -> EngineReplyOutcome {
        _ = (text, filePath)
        return lock.withLock {
            lastReplyRootValue = threadRootId
            actionLogValue.append("sendReply:\(conversationId):\(threadRootId)")
            return replyOutcome
        }
    }

    public func addReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try lock.withLock {
            lastReactionKeyValue = reactionKey
            actionLogValue.append("addReaction:\(conversationId):\(messageId):\(reactionKey)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func removeReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try lock.withLock {
            lastReactionKeyValue = reactionKey
            actionLogValue.append("removeReaction:\(conversationId):\(messageId):\(reactionKey)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func editMessage(conversationId: String, messageId: String, text: String) async throws {
        _ = text
        try lock.withLock {
            actionLogValue.append("edit:\(conversationId):\(messageId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func undoSend(conversationId: String, messageId: String) async throws {
        try lock.withLock {
            actionLogValue.append("undoSend:\(conversationId):\(messageId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func openConversation(conversationId: String) async throws {
        try lock.withLock {
            actionLogValue.append("openConversation:\(conversationId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func markAsUnread(conversationId: String) async throws {
        try lock.withLock {
            actionLogValue.append("markAsUnread:\(conversationId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func setMuted(conversationId: String, muted: Bool) async throws {
        if stalledTargets.contains(conversationId) { try await Task.sleep(for: .seconds(10)) }
        try lock.withLock {
            actionLogValue.append("\(muted ? "mute" : "unmute"):\(conversationId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }

    public func notifyAnyway(conversationId: String) async throws {
        try lock.withLock {
            actionLogValue.append("notifyAnyway:\(conversationId)")
            if let err = failingTargets[conversationId] { throw err }
        }
    }
}
