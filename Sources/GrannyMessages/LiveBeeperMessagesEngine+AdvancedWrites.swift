import GrannyCore
import IMessage
import PlatformSDK

extension LiveBeeperMessagesWriteEngine: MessagesAdvancedWriteEngine {
    public func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        let platform = try session.api()
        guard let message = try await platform.getMessage(threadID: conversationId, messageID: messageId),
              message.threadID == nil || message.threadID == conversationId else { return nil }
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
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        let result: PlatformSDK.MessageSendResult
        do {
            result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                    quotedMessageID: threadRootId)
        } catch {
            if let report = session.takeReports() { return .init(confirmed: false, reportedErrorMessage: report) }
            throw error
        }
        let reported = session.takeReports()
        guard case let .messages(messages) = result, let sent = messages.first else {
            return .init(confirmed: false, reportedErrorMessage: reported)
        }
        return .init(confirmed: true, messageId: sent.id, linkedMessageId: sent.linkedMessageID,
                     reportedErrorMessage: reported)
    }

    private func perform(_ operation: (PlatformAPI) async throws -> Void) async throws {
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
        try await perform { try await $0.editMessage(threadID: conversationId, messageID: messageId, content: text) }
    }

    public func undoSend(conversationId: String, messageId: String) async throws {
        try await perform { try await $0.deleteMessage(threadID: conversationId, messageID: messageId) }
    }

    public func openConversation(conversationId: String) async throws {
        // activityStatus opens the deep link once, without installing a selected-thread activity watcher.
        try await perform { _ = try await $0.getThreadActivityStatus(threadID: conversationId) }
    }

    public func markAsUnread(conversationId: String) async throws {
        try await perform { try await $0.markAsUnread(threadID: conversationId) }
    }

    public func setMuted(conversationId: String, muted: Bool) async throws {
        try await perform { try await $0.updateThread(threadID: conversationId, muted: muted) }
    }

    public func notifyAnyway(conversationId: String) async throws {
        try await perform { try await $0.notifyAnyway(threadID: conversationId) }
    }
}
