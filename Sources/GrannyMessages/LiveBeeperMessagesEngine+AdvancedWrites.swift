import Foundation
import GrannyCore
import IMessage
import PlatformSDK

extension LiveBeeperMessagesWriteEngine: MessagesAdvancedWriteEngine, MessagesIdempotentMarkUnreadEngine {
    public func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        let platform: PlatformAPI
        let message: PlatformSDK.Message?
        do {
            platform = try session.api()
            message = try await platform.getMessage(threadID: conversationId, messageID: messageId)
        } catch {
            throw mapDatabaseError(error)
        }
        guard let message, message.threadID == nil || message.threadID == conversationId else { return nil }
        let snapshot = LiveBeeperMessagesEngine.snapshot(message: message, threadId: conversationId)
        if message.linkedMessageID != nil && message.threadID != nil { return snapshot }
        let guid = messageGUID(fromID: messageId)
        let storedRoot = try store.replyOriginator(conversationId: conversationId, messageGuid: guid)
        guard snapshot.linkedMessageId == nil, let root = storedRoot else { return snapshot }
        return .init(id: snapshot.id, rowId: snapshot.rowId, threadId: snapshot.threadId, timestamp: snapshot.timestamp,
                     editedTimestamp: snapshot.editedTimestamp, senderHandle: snapshot.senderHandle,
                     isFromMe: snapshot.isFromMe, text: snapshot.text, attachments: snapshot.attachments,
                     reactions: snapshot.reactions, linkedMessageId: root, isDeleted: snapshot.isDeleted,
                     isAction: snapshot.isAction, decodeError: snapshot.decodeError)
    }

    public func sendReply(conversationId: String, text: String?, filePath: String?, threadRootId: String)
        async throws -> EngineReplyOutcome {
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        let result: PlatformSDK.MessageSendResult
        do {
            result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                    quotedMessageID: threadRootId)
        } catch {
            // Once UI dispatch has started, never convert post-dispatch errors into pre-dispatch exit 4.
            if let report = session.takeReports() { return .init(confirmed: false, reportedErrorMessage: report) }
            throw error
        }
        let reports = session.takeReportList()
        guard case let .messages(messages) = result,
              let sent = Self.matchingSentMessage(
                  in: messages, expectedConversationId: conversationId,
                  expectedText: text, expectedFilePath: filePath, expectedLink: threadRootId
              ) ?? messages.first else {
            let joined = reports.isEmpty ? nil : reports.joined(separator: "\n")
            return .init(confirmed: false, reportedErrorMessage: joined)
        }
        let contentMatched = Self.matchingSentMessage(
            in: [sent], expectedConversationId: conversationId,
            expectedText: text, expectedFilePath: filePath, expectedLink: threadRootId
        ) != nil
        let relevantReports = reports.filter { report in
            if sent.linkedMessageID == threadRootId, contentMatched,
               report.hasPrefix("imessage sendMessage failed:") {
                return false
            }
            return true
        }
        let reported = relevantReports.isEmpty ? nil : relevantReports.joined(separator: "\n")
        return .init(
            confirmed: contentMatched,
            messageId: sent.id,
            linkedMessageId: sent.linkedMessageID,
            reportedErrorMessage: reported
        )
    }

    private func perform(_ operation: (PlatformAPI) async throws -> Void) async throws {
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        try await operation(platform)
        if let report = session.takeReports() {
            throw GrannyError(code: "write_unconfirmed", message: report, exitCode: .runtimeOrUncertainFailure)
        }
    }

    public func addReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try await perform { try await $0.addReaction(threadID: conversationId, messageID: messageId,
                                                     reactionKey: reactionKey) }
    }

    public func removeReaction(conversationId: String, messageId: String, reactionKey: String) async throws {
        try await perform { try await $0.removeReaction(threadID: conversationId, messageID: messageId,
                                                        reactionKey: reactionKey) }
    }

    public func editMessage(conversationId: String, messageId: String, text: String) async throws {
        let before = try store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
        try await perform { try await $0.editMessage(threadID: conversationId, messageID: messageId, content: text) }
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try await pollUntil(timeoutSeconds: 3, failureCode: "edit_unconfirmed",
                            message: "Edited Message text did not land in Messages database.") {
            let state = try self.store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
            guard state.present, state.dateEdited > before.dateEdited else { return false }
            let platform = try self.session.api()
            guard let updated = try await platform.getMessage(threadID: conversationId, messageID: messageId) else {
                return false
            }
            let actual = updated.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            return actual == wanted
        }
    }

    public func undoSend(conversationId: String, messageId: String) async throws {
        let target: PlatformSDK.Message?
        do {
            let platform = try session.api()
            target = try await platform.getMessage(threadID: conversationId, messageID: messageId)
        } catch {
            throw mapDatabaseError(error)
        }
        if target?.isErrored == true {
            throw GrannyError(
                code: "cannot_undo_failed_message",
                message: "Cannot undo-send a failed Message because Messages would only delete it locally.",
                exitCode: .permissionOrGuardBlocked,
                retrySafe: true
            )
        }
        try await perform { try await $0.deleteMessage(threadID: conversationId, messageID: messageId) }
        try await pollUntil(timeoutSeconds: 3, failureCode: "undo_send_unconfirmed",
                            message: "Unsent Message was not marked retracted in Messages database.") {
            let state = try self.store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
            if state.dateRetracted > 0 { return true }
            let platform = try self.session.api()
            let updated = try await platform.getMessage(threadID: conversationId, messageID: messageId)
            return updated?.isDeleted == true || Self.isPartialUnsend(updated)
        }
    }

    static func isPartialUnsend(_ message: PlatformSDK.Message?) -> Bool {
        guard let message else { return false }
        return message.isAction == true && message.text == "{{sender}} unsent a message"
    }

    public func openConversation(conversationId: String) async throws {
        try await perform { _ = try await $0.getThreadActivityStatus(threadID: conversationId) }
    }

    /// Unconditional toggle used by rung 3 of `mark-read` when resetting a stuck unread badge.
    public func markAsUnread(conversationId: String) async throws {
        try await perform { try await $0.markAsUnread(threadID: conversationId) }
    }

    /// Idempotent user-facing `mark-unread`: skips if already unread, then verifies unread state in `chat.db`.
    func markAsUnreadIfNeeded(conversationId: String) async throws {
        if try store.isConversationUnread(conversationId: conversationId) { return }
        try await perform { try await $0.markAsUnread(threadID: conversationId) }
        try await pollUntil(timeoutSeconds: 3, failureCode: "mark_unread_unconfirmed",
                            message: "Conversation did not become unread in Messages database.") {
            try self.store.isConversationUnread(conversationId: conversationId)
        }
    }

    public func setMuted(conversationId: String, muted: Bool) async throws {
        try await perform { try await $0.updateThread(threadID: conversationId, muted: muted) }
    }

    public func notifyAnyway(conversationId: String) async throws {
        try await perform { try await $0.notifyAnyway(threadID: conversationId) }
    }

    private func pollUntil(
        timeoutSeconds: Double,
        failureCode: String,
        message: String,
        predicate: () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        while true {
            let matched: Bool
            do {
                matched = try await predicate()
            } catch {
                // Readback runs post-dispatch; never let an exit-4 DB open error masquerade as pre-dispatch not_sent.
                let detail = (error as? GrannyError)?.message ?? String(describing: error)
                throw GrannyError(code: failureCode, message: "\(message) (\(detail))",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            if matched { return }
            if ContinuousClock.now >= deadline {
                throw GrannyError(code: failureCode, message: message,
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            try await runtime.sleep(milliseconds: 100)
        }
    }
}
