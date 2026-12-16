import Foundation
import SmithCore
import SmithIdentity

enum MessagesWriteShared {
    static func screenLockedError() -> SmithError {
        SmithError(code: "screen_locked", message: "Messages requires an unlocked screen.",
                   exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Unlock the screen and retry.")
    }

    /// Engines throw a usage, not-found, guard or ambiguity `SmithError` only before anything reaches Messages.
    static func isPreDispatch(_ error: any Error) -> Bool {
        guard let smithError = error as? SmithError else { return false }
        return isTargetLevel(smithError) || smithError.exitCode == .permissionOrGuardBlocked
    }

    /// A target that never resolved: its own receipt fails while the rest of a batch continues.
    static func isTargetLevel(_ error: SmithError) -> Bool {
        [.usageError, .notFound, .ambiguousTarget].contains(error.exitCode)
    }

    /// Writes to an existing Conversation take its exact ID only: no title, name or Handle fallback, and a
    /// Conversation that fails to load is refused before anything reaches Messages.
    static func exactConversation(_ raw: String, readEngine: any MessagesReadEngine) async throws -> String {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw targetNotFound() }
        guard let exact = try await readEngine.lookupConversation(query), exact.id == query else {
            throw targetNotFound()
        }
        if let error = exact.loadError {
            throw SmithError(code: error.code, message: "Conversation \(exact.id) failed to load: \(error.message)",
                             exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
        return exact.id
    }

    static func ambiguous(
        _ candidates: [SmithCandidate], hint: String = "Choose one candidate explicitly."
    ) -> SmithError {
        SmithError(code: "ambiguous_target", message: "Multiple targets match.", exitCode: .ambiguousTarget,
                   retrySafe: true, hint: hint, candidates: candidates)
    }

    static func targetNotFound() -> SmithError {
        SmithError(code: "target_not_found", message: "No Conversation has that exact ID.", exitCode: .notFound,
                   retrySafe: true, hint: "Copy the quoted id from cobble messages list or get.")
    }

    static func messageNotFound() -> SmithError {
        SmithError(code: "message_not_found", message: "Message missing from Conversation.", exitCode: .notFound,
                   retrySafe: true)
    }

    static func describeError(_ error: any Error) -> String {
        if let smithError = error as? SmithError { return smithError.message }
        if let localized = error as? LocalizedError, let text = localized.errorDescription, !text.isEmpty {
            return text
        }
        let localized = error.localizedDescription
        if localized.contains("The operation couldn’t be completed.") || localized.contains("error 1.)") {
            let described = String(describing: error)
            if !described.isEmpty { return described }
        }
        return localized
    }

    /// A real file (`file://`, hex `asset://`, or iCloud-offloaded with no local URL yet), never a virtual plugin.
    static func isDownloadable(_ attachment: EngineAttachmentSnapshot) -> Bool {
        guard attachment.fileName?.lowercased().hasSuffix(".pluginpayloadattachment") != true else { return false }
        guard let srcURL = attachment.srcURL, !srcURL.isEmpty else { return true }
        return localPath(attachment) != nil
    }

    static func localPath(_ attachment: EngineAttachmentSnapshot) -> String? {
        attachment.srcURL.flatMap(URL.init(string:)).flatMap(MessagesReadRendering.localAttachmentPath)
    }

    /// The canonical attachments when exactly the expected IDs are present, settled, and readable regular files.
    static func readyAttachments(
        _ attachments: [EngineAttachmentSnapshot], expected: Set<String>
    ) -> [MessageAttachmentItem]? {
        let matching = attachments.filter { expected.contains($0.id) }
        guard Set(matching.map(\.id)) == expected else { return nil }
        for attachment in matching {
            guard !attachment.isLoading, let path = localPath(attachment) else { return nil }
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true, FileManager.default.isReadableFile(atPath: path) else { return nil }
        }
        let rendering = MessagesReadRendering()
        return matching.map(rendering.makeAttachment)
    }
}

extension MessagesWriteService {
    public static func requireConversationID(_ identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify a Conversation ID.", exitCode: .usageError)
        }
    }

    public static func requireMessage(_ identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify a Message ID.", exitCode: .usageError)
        }
    }

    public static func requireText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify nonempty text.", exitCode: .usageError)
        }
    }

    static func requireRegularReadableFile(_ path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw SmithError(code: "file_not_found", message: "Attachment file not found.", exitCode: .notFound)
        }
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey])
        guard values?.isRegularFile == true, FileManager.default.isReadableFile(atPath: path) else {
            throw SmithError(code: "invalid_file", message: "Attachment must be a readable regular file.",
                             exitCode: .usageError)
        }
    }

    func conversation(_ raw: String) async throws -> String {
        try await MessagesWriteShared.exactConversation(raw, readEngine: readEngine)
    }

    /// The exact requested part, which the engine returns only when `chat_message_join` places it in `target`.
    func member(_ messageId: String, in target: String) async throws -> EngineMessageSnapshot {
        guard let message = try await writeEngine.lookupMessage(conversationId: target, messageId: messageId),
              message.id == messageId else { throw MessagesWriteShared.messageNotFound() }
        return message
    }

    func requireUnlocked() throws {
        if isScreenLocked() { throw MessagesWriteShared.screenLockedError() }
    }

    /// Blocks when incoming Messages arrived after `anchor`, showing the newest 20.
    func checkLatest(_ target: String, after anchor: String) async throws {
        let unseen = try await writeEngine.newestIncomingMessages(conversationId: target, afterMessageId: anchor)
        guard !unseen.isEmpty else { return }
        let hidden = unseen.count - 20
        throw SmithError(code: "new_messages_arrived", message: "New incoming Messages arrived.",
                         exitCode: .permissionOrGuardBlocked, retrySafe: true,
                         hint: "Read the new Messages before writing."
                             + (hidden > 0 ? " \(hidden) earlier new Messages are not shown." : ""),
                         newMessages: Array(unseen.suffix(20)))
    }

    /// Clears a Conversation's unread state after a verified write when enabled.
    func cleanup(_ target: String, enabled: Bool) async -> (marked: Bool, warning: String?) {
        guard enabled else { return (false, nil) }
        do {
            guard try await writeEngine.readObservation(conversationId: target) == .unread else { return (false, nil) }
            try requireUnlocked()
            try await writeEngine.sendReadReceipt(conversationId: target)
            if try await writeEngine.readObservation(conversationId: target) == .unread {
                return (false, "Conversation remains unread after cleanup.")
            }
            return (true, nil)
        } catch {
            return (false, "Read receipt cleanup failed: \(MessagesWriteShared.describeError(error))")
        }
    }
}

/// What one targeted dispatch did: `noOp` carries why nothing was sent, so no cleanup follows.
enum EngineDispatchResult: Sendable, Equatable {
    case applied
    case noOp(String)
}

extension MessagesWriteService {
    /// Adds a Reaction, or removes it with `remove`. Removal and an already-satisfied add never run cleanup, and
    /// an explicit `markRead` with `remove` is a usage error.
    public func react(_ options: MessagesReactionOptions) async throws -> MessagesWritePage {
        if options.remove && options.markRead != nil {
            throw SmithError(code: "usage_error", message: "--mark-read does not apply with --remove.",
                             exitCode: .usageError)
        }
        try Self.requireMessage(options.messageId)
        let key = try Self.reactionKey(options.reaction)
        let active = !options.remove
        let markRead = active ? options.markRead ?? config.messages.autoMarkRead : nil
        return try await single(target: options.target, message: options.messageId, cleanup: markRead,
                                warning: active ? "react_unconfirmed" : "unreact_unconfirmed") { target, _ in
            let outcome = try await self.writeEngine.setReaction(
                conversationId: target, messageId: options.messageId, reactionKey: key, active: active
            )
            return outcome == .alreadySatisfied
                ? .noOp("The Reaction was already in that state; nothing was sent.") : .applied
        }
    }

    public func edit(_ options: MessagesEditOptions) async throws -> MessagesWritePage {
        try Self.requireMessage(options.messageId)
        try Self.requireText(options.text)
        return try await single(target: options.target, message: options.messageId,
                                warning: "edit_unconfirmed") { target, _ in
            try await self.writeEngine.editMessage(conversationId: target, messageId: options.messageId,
                                                   text: options.text)
            return .applied
        }
    }

    /// One targeted write. A guard `dispatch` throws stays pre-dispatch (exit `4`) while any other failure becomes
    /// an Uncertain Write; cleanup follows only an applied change.
    func single(
        target raw: String, message: String? = nil, cleanup enabled: Bool? = nil, warning: String,
        dispatch: (String, EngineMessageSnapshot?) async throws -> EngineDispatchResult
    ) async throws -> MessagesWritePage {
        try Self.requireConversationID(raw)
        let target = try await conversation(raw)
        let snapshot = try await message.asyncMap { try await member($0, in: target) }
        try requireUnlocked()
        let result: EngineDispatchResult
        do {
            result = try await dispatch(target, snapshot)
        } catch where !MessagesWriteShared.isPreDispatch(error) {
            let receipt = WriteReceiptItem(
                conversationId: target, status: "uncertain", retrySafe: false, targetMessageId: message,
                warning: warning, hint: "Check the Conversation before retrying.",
                nextCommand: MessagesFormatting.getCommand(for: target),
                error: .init(code: (error as? SmithError)?.code ?? warning,
                             message: MessagesWriteShared.describeError(error))
            )
            return .receipts([receipt], partialFailure: true)
        }
        let receipt = WriteReceiptItem(conversationId: target, status: "verified", targetMessageId: message)
        if case let .noOp(hint) = result { return .receipts([receipt.with(hint: hint)]) }
        return await withCleanup(.receipts([receipt]), target: target, enabled: enabled ?? false)
    }

    /// Sets one state field on each Conversation ID, each with its own Write Receipt. A missing or unreadable ID
    /// fails alone and the rest continue; an already-satisfied state is verified without a toggle.
    public func update(_ options: MessagesUpdateOptions) async throws -> MessagesWritePage {
        try Self.validateUpdate(options)
        try requireUnlocked()
        let warning: String = switch options.field {
        case .read(true): "mark_read_unconfirmed"
        case .read(false): "mark_unread_unconfirmed"
        case .muted(true): "mute_unconfirmed"
        case .muted(false): "unmute_unconfirmed"
        }
        return try await sequential(options.targets, independent: true, describe: { ($0, nil) }, warning: warning,
                                    run: { raw in
            let target: String
            do {
                target = try await self.conversation(raw)
            } catch let error as SmithError where error.exitCode != .permissionOrGuardBlocked {
                return WriteReceiptItem(
                    conversationId: raw, status: "failed", retrySafe: error.retrySafe, hint: error.hint,
                    error: .init(code: error.code, message: error.message), candidates: error.candidates
                )
            }
            switch options.field {
            case .read(true): return try await self.markRead(target)
            case .read(false): return try await self.markUnread(target)
            case let .muted(muted): return try await self.setMuted(muted, target)
            }
        })
    }

    public static func validateUpdate(_ options: MessagesUpdateOptions) throws {
        guard !options.targets.isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify at least one Conversation ID.",
                             exitCode: .usageError)
        }
        for target in options.targets { try requireConversationID(target) }
        guard Set(options.targets).count == options.targets.count else {
            throw SmithError(code: "usage_error", message: "Each Conversation ID may appear once.",
                             exitCode: .usageError)
        }
    }

    /// Sends a read receipt and verifies `chat.db` no longer shows the Conversation unread. An already-read
    /// Conversation, or one with no incoming Message, is a verified no-op: no receipt is sent.
    func markRead(_ target: String) async throws -> WriteReceiptItem {
        let receipt = WriteReceiptItem(conversationId: target, status: "verified", read: true)
        switch try await writeEngine.readObservation(conversationId: target) {
        case .read: return receipt.with(hint: "Already read; nothing was sent.")
        case .noIncomingRows: return receipt.with(hint: "No incoming Messages; no read receipt was sent.")
        case .unread: break
        }
        try requireUnlocked()
        var failure: (any Error)?
        do {
            try await writeEngine.sendReadReceipt(conversationId: target)
        } catch where !MessagesWriteShared.isPreDispatch(error) {
            failure = error // Beeper also throws on a readback timeout; chat.db decides.
        }
        let unread = try? await writeEngine.readObservation(conversationId: target) == .unread
        guard unread == false else {
            return receipt.uncertain(warning: "mark_read_unconfirmed",
                                     hint: failure.map(MessagesWriteShared.describeError)
                                         ?? "Check unread state in Messages.")
        }
        return receipt
    }

    /// Mute means permanent Hide Alerts. Beeper proves a positive mute, but it reads an unavailable preference
    /// list as "not muted", so an unmute cannot be proved and stays uncertain.
    func setMuted(_ muted: Bool, _ target: String) async throws -> WriteReceiptItem {
        try requireUnlocked()
        try await writeEngine.setMuted(conversationId: target, muted: muted)
        let receipt = WriteReceiptItem(conversationId: target, status: "verified", muted: muted)
        guard muted else {
            return receipt.uncertain(warning: "unmute_unproved",
                                     hint: "Messages cannot prove Hide Alerts is off; check it in the Conversation's "
                                         + "details in Messages before retrying.")
        }
        return receipt
    }
}

extension MessagesWriteService {
    static func unconfirmedCreation(conversationId: String?, handles: [String], hint: String) -> MessagesWritePage {
        let next = conversationId.map(MessagesFormatting.getCommand(for:))
            ?? "cobble messages list --with \(MessagesFormatting.shellQuoted(handles.first ?? ""))"
        return .receipts([.init(conversationId: conversationId, status: "uncertain", retrySafe: false,
                                warning: "create_thread_unconfirmed", hint: hint, nextCommand: next)],
                         partialFailure: true)
    }

    /// Polls the exact-participant Conversations until exactly one gained a new outgoing Message.
    func settle(
        handles: Set<String>, before: [ParticipantConversationSnapshot], expectedConversationId: String?
    ) async throws -> ParticipantConversationSnapshot? {
        let beforeByChat = Dictionary(before.map { ($0.conversationId, $0.latestMessageId) },
                                      uniquingKeysWith: { first, _ in first })
        for attempt in 0..<12 {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(250)) }
            let changed = try await writeEngine.matchingConversations(normalizedHandles: handles).filter {
                if let expectedConversationId, $0.conversationId != expectedConversationId { return false }
                guard let latest = $0.latestMessageId else { return false }
                return beforeByChat[$0.conversationId] != latest
            }
            if changed.count == 1 { return changed.first }
            if changed.count > 1 { return nil }
        }
        return nil
    }
}
