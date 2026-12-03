import Foundation
import SmithCore
import SmithIdentity

/// Orchestrates Wave C write verbs (`reply`, `react`, `unreact`, `edit`, `undo-send`,
/// `mark-read`, `mark-unread`, `mute`, `unmute`, `notify-anyway`) and SIP-on non-goal guards.
public struct MessagesAdvancedWriteService: Sendable {
    let writeEngine: any MessagesAdvancedWriteEngine
    let readEngine: any MessagesReadEngine
    let contactResolver: ContactResolver
    let runtime: any WriteHostRuntime
    let batchTargetTimeout: Duration
    let config: SmithConfig

    public init(
        writeEngine: any MessagesAdvancedWriteEngine,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        runtime: any WriteHostRuntime,
        config: SmithConfig = .default,
        batchTargetTimeout: Duration = .seconds(15)
    ) {
        self.writeEngine = writeEngine
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.runtime = runtime
        self.config = config
        self.batchTargetTimeout = batchTargetTimeout
    }

    public static func unsupportedSIPOnError(feature: String) -> SmithError {
        SmithError(
            code: "unsupported_sip_on",
            message: "\(feature) is not supported with System Integrity Protection enabled.",
            exitCode: .usageError,
            retrySafe: false,
            hint: "Cobblesmith keeps System Integrity Protection enabled; perform this action manually in Messages."
        )
    }

    public static func validateReply(_ options: MessagesReplyOptions) throws {
        guard options.text == nil || options.filePath == nil else {
            throw SmithError(code: "usage_error", message: "Choose one reply item.", exitCode: .usageError,
                             hint: "Send file and text replies as two separate commands.")
        }
        try requireMessage(options.messageId)
        if let text = options.text { try requireText(text) }
        try MessagesWriteService.validateSend(.init(target: options.target, texts: options.text.map { [$0] } ?? [],
                                                    filePath: options.filePath))
    }

    public func reply(_ options: MessagesReplyOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try Self.validateReply(options)
        let target = try await conversation(options.target)
        guard let message = try await writeEngine.lookupMessage(conversationId: target, messageId: options.messageId),
              SentMessageExpectation.sameConversation(message.threadId, target) else {
            throw SmithError(code: "message_not_found", message: "Message missing from Conversation.",
                             exitCode: .notFound, retrySafe: true)
        }
        let root = message.linkedMessageId ?? message.id
        let meta = metadata("reply", dryRun: options.dryRun)
        if meta.dryRun {
            return .init(meta: meta, results: [.init(conversationId: target, status: "dry_run",
                                                     targetMessageId: options.messageId, threadRootId: root,
                                                     hint: "Would reply to Thread Root \(root).")])
        }
        try requireUnlocked()
        if let anchor = options.expectLatest {
            try await checkLatest(target, after: anchor)
            try requireUnlocked()
        }
        let outcome: EngineReplyOutcome
        do {
            outcome = try await writeEngine.sendReply(conversationId: target, text: options.text,
                                                      filePath: options.filePath, threadRootId: root)
        } catch {
            if MessagesWriteShared.isPreDispatchPermissionOrGuard(error) { throw error }
            let receipt = WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                          targetMessageId: options.messageId, threadRootId: root,
                                          warning: "reply_unconfirmed", hint: Self.describeError(error),
                                          nextCommand: MessagesFormatting.threadCommand(for: target))
            return .init(meta: meta, results: [receipt], exitCode: .runtimeOrUncertainFailure)
        }
        let mismatch = outcome.reportedErrorMessage != nil || outcome.linkedMessageId != root
        guard !mismatch, outcome.confirmed else {
            let receipt = WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                          sentMessageId: outcome.messageId, targetMessageId: options.messageId,
                                          threadRootId: root,
                                          warning: mismatch ? "reply_thread_mismatch" : "reply_unconfirmed",
                                          hint: outcome.reportedErrorMessage
                                              ?? "Check the sent reply link and Thread Root before retrying.",
                                          nextCommand: MessagesFormatting.threadCommand(for: target))
            return .init(meta: meta, results: [receipt], exitCode: .runtimeOrUncertainFailure)
        }
        let cleanup = await cleanup(target, enabled: options.markRead)
        return .init(meta: meta, results: [.init(conversationId: target, status: "verified",
                                                 sentMessageId: outcome.messageId, targetMessageId: options.messageId,
                                                 threadRootId: root, markedRead: cleanup.marked,
                                                 warning: cleanup.warning)])
    }

    public func react(_ options: MessagesReactionOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try await reaction(options, adding: true)
    }

    public func unreact(_ options: MessagesReactionOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try await reaction(options, adding: false)
    }

    private func reaction(_ options: MessagesReactionOptions, adding: Bool) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        if options.isSticker { throw Self.unsupportedSIPOnError(feature: "Sticker reactions") }
        try Self.requireMessage(options.messageId)
        let key = try Self.reactionKey(options.reaction)
        let meta = metadata(adding ? "react" : "unreact", dryRun: options.dryRun)
        let markRead = adding ? options.markRead ?? config.messages.autoMarkRead : nil
        return try await single(meta, target: options.target, message: options.messageId,
                                cleanupEnabled: markRead) { target in
            if adding {
                try await writeEngine.addReaction(conversationId: target, messageId: options.messageId,
                                                  reactionKey: key)
            } else {
                try await writeEngine.removeReaction(conversationId: target, messageId: options.messageId,
                                                     reactionKey: key)
            }
        }
    }

    public func edit(_ options: MessagesEditOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        if options.richFormat { throw Self.unsupportedSIPOnError(feature: "Rich formatting") }
        if options.effect != nil { throw Self.unsupportedSIPOnError(feature: "Message effects") }
        try Self.requireMessage(options.messageId)
        try Self.requireText(options.text)
        return try await single(metadata("edit", dryRun: options.dryRun), target: options.target,
                                message: options.messageId) { target in
            try await writeEngine.editMessage(conversationId: target, messageId: options.messageId, text: options.text)
        }
    }

    public func undoSend(_ options: MessagesUndoSendOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        if options.deleteForMe { throw Self.unsupportedSIPOnError(feature: "Delete for me") }
        try Self.requireMessage(options.messageId)
        return try await single(metadata("undo-send", dryRun: options.dryRun), target: options.target,
                                message: options.messageId) { target in
            try await writeEngine.undoSend(conversationId: target, messageId: options.messageId)
        }
    }

    public func notifyAnyway(_ options: MessagesNotifyAnywayOptions) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        try await single(metadata("notify-anyway", dryRun: options.dryRun), target: options.target) { target in
            try await writeEngine.notifyAnyway(conversationId: target)
        }
    }

    public func markRead(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try await batch("mark-read", options) { target in
            let verified = WriteReceiptItem(conversationId: target, status: "verified", markedRead: true)
            // Beeper also throws on a readback timeout. Recheck the database after each rung.
            try? await writeEngine.sendReadReceipt(conversationId: target)
            guard try await writeEngine.isConversationUnread(conversationId: target) else { return verified }

            try requireUnlocked()
            try? await writeEngine.openConversation(conversationId: target)
            guard try await writeEngine.isConversationUnread(conversationId: target) else { return verified }

            try requireUnlocked()
            try await writeEngine.markAsUnread(conversationId: target)
            do {
                try requireUnlocked()
                try? await writeEngine.sendReadReceipt(conversationId: target)
                try requireUnlocked()
                try? await writeEngine.openConversation(conversationId: target)
                guard try await writeEngine.isConversationUnread(conversationId: target) else { return verified }
                return .init(conversationId: target, status: "uncertain", retrySafe: false, markedRead: false,
                             warning: "still_unread_after_ladder", hint: "Check unread state in Messages.",
                             nextCommand: MessagesFormatting.threadCommand(for: target))
            } catch {
                // Rung 3 already mutated Messages; any subsequent guard or DB failure is uncertain, never retry-safe.
                return .init(
                    conversationId: target, status: "uncertain", retrySafe: false, markedRead: false,
                    warning: "mark_read_unconfirmed", hint: "Check unread state in Messages before retrying.",
                    nextCommand: MessagesFormatting.threadCommand(for: target),
                    error: .init(code: (error as? SmithError)?.code ?? "mark_read_unconfirmed",
                                 message: Self.describeError(error))
                )
            }
        }
    }

    public func markUnread(_ options: MessagesBatchTargetOptions) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        try await batch("mark-unread", options) { target in
            if let idempotent = writeEngine as? any MessagesIdempotentMarkUnreadEngine {
                try await idempotent.markAsUnreadIfNeeded(conversationId: target)
            } else {
                try await writeEngine.markAsUnread(conversationId: target)
            }
            return .init(conversationId: target, status: "verified")
        }
    }

    public func mute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try await setMuted(true, options)
    }

    public func unmute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        try await setMuted(false, options)
    }

    private func setMuted(_ muted: Bool, _ options: MessagesBatchTargetOptions) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        try await batch(muted ? "mute" : "unmute", options) { target in
            try await writeEngine.setMuted(conversationId: target, muted: muted)
            return .init(conversationId: target, status: "verified")
        }
    }
}
