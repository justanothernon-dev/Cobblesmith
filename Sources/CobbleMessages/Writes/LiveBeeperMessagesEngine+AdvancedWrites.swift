import Foundation
import SmithCore
import IMessage
import PlatformSDK

extension LiveBeeperMessagesWriteEngine {
    /// The exact part, only when `chat_message_join` positively places its Message in `conversationId` (never
    /// inferred from a missing `threadID`). A part without its own link takes the scoped stored Thread Root.
    public func lookupMessage(conversationId: String, messageId: String) async throws -> EngineMessageSnapshot? {
        let message: PlatformSDK.Message?
        do {
            let guid = messageGUID(fromID: messageId)
            guard try store.conversationGuids(containingMessageGuid: guid).contains(conversationId) else { return nil }
            message = try await session.api().getMessage(threadID: conversationId, messageID: messageId)
        } catch {
            throw store.mapDatabaseError(error)
        }
        guard let message, message.id == messageId else { return nil }
        let snapshot = LiveBeeperMessagesEngine.snapshot(message: message, threadId: conversationId)
        guard message.linkedMessageID == nil,
              let root = try store.replyOriginator(conversationId: conversationId,
                                                   messageGuid: messageGUID(fromID: messageId)) else { return snapshot }
        return .init(id: snapshot.id, rowId: snapshot.rowId, threadId: snapshot.threadId, timestamp: snapshot.timestamp,
                     editedTimestamp: snapshot.editedTimestamp, senderHandle: snapshot.senderHandle,
                     isFromMe: snapshot.isFromMe, text: snapshot.text, attachments: snapshot.attachments,
                     reactions: snapshot.reactions, links: snapshot.links, buttons: snapshot.buttons,
                     linkedMessageId: root, isDeleted: snapshot.isDeleted, isAction: snapshot.isAction,
                     decodeError: snapshot.decodeError, isErrored: snapshot.isErrored, sendStatus: snapshot.sendStatus)
    }

    public func conversationIds(containingMessage messageId: String) async throws -> Set<String> {
        Set(try store.conversationGuids(containingMessageGuid: messageGUID(fromID: messageId)))
    }

    /// Proves every reaction against `chat.db`, because Beeper's own wait can be satisfied by an unrelated
    /// reaction: a self row for the exact `(associated_message_guid, associated_message_type,`
    /// `associated_message_emoji)` key and direction must appear after the pre-dispatch `maxRowId`, and the latest
    /// self row for that key must leave the requested state. Retry reports drain once that evidence holds.
    public func setReaction(
        conversationId: String, messageId: String, reactionKey: String, active: Bool
    ) async throws -> EngineReactionOutcome {
        let key = ReactionStorageKey(reactionKey)
        let before = try store.selfReactionState(partId: messageId, key: key)
        if (before.latestIsActive ?? false) == active { return .alreadySatisfied }
        let (platform, finish) = try beginWrite()
        defer { finish() }
        var dispatchError: (any Error)?
        do {
            if active {
                try await platform.addReaction(threadID: conversationId, messageID: messageId, reactionKey: reactionKey)
            } else {
                try await platform.removeReaction(threadID: conversationId, messageID: messageId,
                                                  reactionKey: reactionKey)
            }
        } catch {
            if let refusal = Self.preDispatch(error) { throw refusal }
            dispatchError = error
        }
        let wanted = active ? key.addType : key.removeType
        try await pollUntil(timeoutSeconds: 3, failureCode: active ? "react_unconfirmed" : "unreact_unconfirmed",
                            message: dispatchError.map(detail) ?? "The reaction did not land in Messages database.") {
            let after = try self.store.selfReactionState(partId: messageId, key: key, newerThan: before.maxRowId)
            return after.newerSelfTypes.contains(wanted) && after.latestIsActive == active
        }
        _ = session.takeReports()
        return .applied
    }

    public func editMessage(conversationId: String, messageId: String, text: String) async throws {
        let before = try store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
        try await perform { try await $0.editMessage(threadID: conversationId, messageID: messageId, content: text) }
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try await pollUntil(timeoutSeconds: 3, failureCode: "edit_unconfirmed",
                            message: "Edited Message text did not land in Messages database.") {
            let state = try self.store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
            guard state.present, state.dateEdited > before.dateEdited else { return false }
            let updated = try await self.session.api().getMessage(threadID: conversationId, messageID: messageId)
            return updated?.id == messageId && updated?.text?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted
        }
    }

    /// The service already refused failed and pending targets from its snapshot; this proves the exact part
    /// was retracted, and a part that cannot be read back stays uncertain.
    public func undoSend(conversationId: String, messageId: String) async throws {
        try await perform { try await $0.deleteMessage(threadID: conversationId, messageID: messageId) }
        try await pollUntil(timeoutSeconds: 3, failureCode: "undo_send_unconfirmed",
                            message: "Unsent Message was not marked retracted in Messages database.") {
            let state = try self.store.messageMutationState(conversationId: conversationId, messageGuid: messageId)
            if state.dateRetracted > 0 { return true }
            let updated = try await self.session.api().getMessage(threadID: conversationId, messageID: messageId)
            guard let updated, updated.id == messageId else { return false }
            return updated.isDeleted == true || Self.isPartialUnsend(updated)
        }
    }

    static func isPartialUnsend(_ message: PlatformSDK.Message?) -> Bool {
        guard let message else { return false }
        return message.isAction == true && message.text == "{{sender}} unsent a message"
    }

    /// Unconditional toggle; the service skips already-unread and refuses unprovable Conversations first.
    public func markAsUnread(conversationId: String) async throws {
        try await perform { try await $0.markAsUnread(threadID: conversationId) }
        try await pollUntil(timeoutSeconds: 3, failureCode: "mark_unread_unconfirmed",
                            message: "Conversation did not become unread in Messages database.") {
            try self.store.readObservation(conversationId: conversationId) == .unread
        }
    }

    public func setMuted(conversationId: String, muted: Bool) async throws {
        try await perform { try await $0.updateThread(threadID: conversationId, muted: muted) }
    }

    public func notifyAnyway(conversationId: String) async throws {
        try await perform { try await $0.notifyAnyway(threadID: conversationId) }
    }

    /// GUID-only SDK call: the service has already proved the Message joins exactly this one Conversation.
    public func loadAttachment(conversationId: String, messageId: String) async throws {
        try await perform { try await $0.loadAttachment(messageID: messageId) }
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
                let detail = (error as? SmithError)?.message ?? String(describing: error)
                throw SmithError(code: failureCode, message: "\(message) (\(detail))",
                                 exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            if matched { return }
            if ContinuousClock.now >= deadline {
                throw SmithError(code: failureCode, message: message,
                                 exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
