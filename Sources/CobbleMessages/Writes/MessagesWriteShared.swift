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

    static func resolveHandles(_ raw: String, contactResolver: ContactResolver) throws -> [String] {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw targetNotFound() }
        if HandleKeys.looksLikeHandle(value) { return [contactResolver.normalizeHandle(value)] }
        let card: ContactCard
        do {
            card = try contactResolver.resolveByName(value)
        } catch let error as SmithError where error.exitCode == .ambiguousTarget {
            throw ambiguous(error.candidates ?? [])
        }
        let handles = Set((card.phoneHandles + card.emailHandles).map(contactResolver.normalizeHandle)).sorted()
        guard !handles.isEmpty else { throw targetNotFound() }
        return handles
    }

    static func resolveConversationTarget(
        _ raw: String, readEngine: any MessagesReadEngine, contactResolver: ContactResolver
    ) async throws -> String {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw targetNotFound() }
        if let exact = try await readEngine.lookupConversation(query) { return exact.id }
        if let titled = try await MessagesTargetMatching.resolveTitle(
            query, engine: readEngine, contactResolver: contactResolver
        ) {
            return titled.id
        }
        if query.contains(";") { throw targetNotFound() }
        let handles: [String]
        do {
            handles = try resolveHandles(query, contactResolver: contactResolver)
        } catch let error as SmithError where error.exitCode == .notFound {
            throw targetNotFound()
        }
        let chats = try await readEngine.conversations(matchingHandles: Set(handles))
        if let failed = chats.first(where: { $0.loadError != nil }), let error = failed.loadError {
            throw SmithError(
                code: error.code,
                message: "Could not resolve target because candidate Conversation \(failed.id) failed to load: "
                    + error.message,
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        let matches = MessagesTargetMatching.singleConversations(
            chats, handles: Set(handles), normalize: contactResolver.normalizeHandle
        )
        guard let match = matches.first else { throw targetNotFound() }
        guard matches.count == 1 else {
            throw ambiguous(matches.sorted { $0.id < $1.id }.map {
                SmithCandidate(id: $0.id, displayName: $0.title ?? $0.id, handles: $0.participants.map(\.handle))
            })
        }
        return match.id
    }

    static func ambiguous(_ candidates: [SmithCandidate]) -> SmithError {
        SmithError(code: "ambiguous_target", message: "Multiple targets match.", exitCode: .ambiguousTarget,
                   retrySafe: true, hint: "Choose one candidate explicitly.", candidates: candidates)
    }

    static func targetNotFound() -> SmithError {
        SmithError(code: "target_not_found", message: "No matching target.", exitCode: .notFound, retrySafe: true)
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
        let rendering = MessagesReadRendering(view: .full)
        return matching.map(rendering.makeAttachment)
    }
}

extension MessagesWriteService {
    static func requireMessage(_ identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify a Message ID.", exitCode: .usageError)
        }
    }

    static func requireText(_ text: String) throws {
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
        try await MessagesWriteShared.resolveConversationTarget(
            raw, readEngine: readEngine, contactResolver: contactResolver
        )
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

extension MessagesWriteService {
    public func react(_ options: MessagesReactionOptions) async throws -> MessagesWritePage {
        try await reaction(options, active: true)
    }

    public func unreact(_ options: MessagesReactionOptions) async throws -> MessagesWritePage {
        try await reaction(options, active: false)
    }

    private func reaction(_ options: MessagesReactionOptions, active: Bool) async throws -> MessagesWritePage {
        try Self.requireMessage(options.messageId)
        let key = try Self.reactionKey(options.reaction)
        let markRead = active ? options.markRead ?? config.messages.autoMarkRead : nil
        return try await single(target: options.target, message: options.messageId, cleanup: markRead,
                                warning: active ? "react_unconfirmed" : "unreact_unconfirmed") { target, _ in
            let outcome = try await self.writeEngine.setReaction(
                conversationId: target, messageId: options.messageId, reactionKey: key, active: active
            )
            return outcome == .alreadySatisfied ? "The reaction was already in that state; nothing was sent." : nil
        }
    }

    public func edit(_ options: MessagesEditOptions) async throws -> MessagesWritePage {
        try Self.requireMessage(options.messageId)
        try Self.requireText(options.text)
        return try await single(target: options.target, message: options.messageId,
                                warning: "edit_unconfirmed") { target, _ in
            try await self.writeEngine.editMessage(conversationId: target, messageId: options.messageId,
                                                   text: options.text)
            return nil
        }
    }

    public func notifyAnyway(_ options: MessagesNotifyAnywayOptions) async throws -> MessagesWritePage {
        try await single(target: options.target, warning: "notify_anyway_unconfirmed") { target, _ in
            try await self.writeEngine.notifyAnyway(conversationId: target)
            return nil
        }
    }

    /// One targeted write. `dispatch` returns an optional hint; a guard it throws stays pre-dispatch (exit `4`)
    /// while any other failure becomes an Uncertain Write.
    func single(
        target raw: String, message: String? = nil, cleanup enabled: Bool? = nil, warning: String,
        dispatch: (String, EngineMessageSnapshot?) async throws -> String?
    ) async throws -> MessagesWritePage {
        let target = try await conversation(raw)
        let snapshot = try await message.asyncMap { try await member($0, in: target) }
        try requireUnlocked()
        let hint: String?
        do {
            hint = try await dispatch(target, snapshot)
        } catch where !MessagesWriteShared.isPreDispatch(error) {
            let receipt = WriteReceiptItem(
                conversationId: target, status: "uncertain", retrySafe: false, targetMessageId: message,
                warning: warning, hint: "Check the Conversation before retrying.",
                nextCommand: MessagesFormatting.threadCommand(for: target),
                error: .init(code: (error as? SmithError)?.code ?? warning,
                             message: MessagesWriteShared.describeError(error))
            )
            return .receipts([receipt], partialFailure: true)
        }
        let result = await enabled.asyncMap { await cleanup(target, enabled: $0) }
        return .receipts([.init(conversationId: target, status: "verified", targetMessageId: message,
                                markedRead: result?.marked, warning: result?.warning, hint: hint)])
    }

    /// Sends a read receipt and verifies `chat.db` no longer shows the Conversation unread.
    public func markRead(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage {
        try await batch("mark-read", options) { target in
            try self.requireUnlocked()
            var failure: (any Error)?
            do {
                try await self.writeEngine.sendReadReceipt(conversationId: target)
            } catch where !MessagesWriteShared.isPreDispatch(error) {
                failure = error // Beeper also throws on a readback timeout; chat.db decides.
            }
            let unread = try? await self.writeEngine.readObservation(conversationId: target) == .unread
            guard unread == false else {
                return WriteReceiptItem(conversationId: target, status: "uncertain", markedRead: false)
                    .uncertain(warning: "mark_read_unconfirmed",
                               hint: failure.map(MessagesWriteShared.describeError)
                                   ?? "Check unread state in Messages.")
            }
            return .init(conversationId: target, status: "verified", markedRead: true)
        }
    }

    public func mute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage {
        try await setMuted(true, options)
    }

    public func unmute(_ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage {
        try await setMuted(false, options)
    }

    private func setMuted(_ muted: Bool, _ options: MessagesBatchTargetOptions) async throws -> MessagesWritePage {
        try await batch(muted ? "mute" : "unmute", options) { target in
            try self.requireUnlocked()
            try await self.writeEngine.setMuted(conversationId: target, muted: muted)
            return .init(conversationId: target, status: "verified")
        }
    }

    /// Resolves and writes each target in turn on the Write Lane (see `sequential` for the phase rules).
    func batch(
        _ verb: String, _ options: MessagesBatchTargetOptions,
        perTarget: (String) async throws -> WriteReceiptItem
    ) async throws -> MessagesWritePage {
        guard !options.targets.isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify at least one target.", exitCode: .usageError)
        }
        try requireUnlocked()
        let warning = verb.replacingOccurrences(of: "-", with: "_") + "_unconfirmed"
        return try await sequential(options.targets, describe: { ($0, nil) }, warning: warning, run: { raw in
            let target: String
            do {
                target = try await self.conversation(raw)
            } catch let error as SmithError where error.exitCode != .permissionOrGuardBlocked {
                return WriteReceiptItem(
                    conversationId: raw, status: "failed", retrySafe: error.retrySafe, hint: error.hint,
                    error: .init(code: error.code, message: error.message), candidates: error.candidates
                )
            }
            return try await perTarget(target)
        })
    }
}

extension MessagesWriteService {
    static func unconfirmedCreation(conversationId: String?, hint: String) -> MessagesWritePage {
        let next = conversationId.map(MessagesFormatting.threadCommand(for:)) ?? "cobble messages recent"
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
    }}
