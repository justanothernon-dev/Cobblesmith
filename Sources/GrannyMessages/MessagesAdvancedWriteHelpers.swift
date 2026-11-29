import Foundation
import GrannyCore

extension MessagesAdvancedWriteService {
    static func requireMessage(_ identifier: String) throws {
        guard !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GrannyError(code: "usage_error", message: "Specify a Message ID.", exitCode: .usageError)
        }
    }

    static func requireText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GrannyError(code: "usage_error", message: "Specify nonempty text.", exitCode: .usageError)
        }
    }

    public static func reactionKey(_ value: String) throws -> String {
        let lower = value.lowercased()
        if ["heart", "like", "dislike", "laugh", "emphasize", "question"].contains(lower) { return lower }
        let scalars = value.unicodeScalars
        // ASCII digits, # and * have the emoji property only as bases for keycap sequences.
        let emoji = scalars.contains { $0.properties.isEmoji && !$0.isASCII }
        let keycapBase = scalars.first.map { "0123456789#*".unicodeScalars.contains($0) } ?? false
        let keycap = keycapBase && scalars.contains("\u{20E3}")
        guard value.count == 1, emoji || keycap else {
            throw GrannyError(code: "usage_error", message: "Specify a tapback name or one emoji.",
                             exitCode: .usageError)
        }
        return value
    }

    func checkLatest(_ target: String, after anchor: String) async throws {
        let unseen = try await writeEngine.newestIncomingMessages(conversationId: target, afterMessageId: anchor)
        guard unseen.isEmpty else {
            throw GrannyError(code: "new_messages_arrived", message: "New incoming Messages arrived.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true,
                             hint: "Read the new Messages before replying.", newMessages: unseen)
        }
    }

    func requireUnlocked() throws {
        if runtime.isScreenLocked() {
            throw GrannyError(code: "screen_locked", message: "Messages requires an unlocked screen.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Unlock the screen and retry.")
        }
    }

    func metadata(_ verb: String, dryRun: Bool?) -> GrannyMeta {
        .init(command: "messages \(verb)", dryRun: dryRun ?? config.messages.defaultDryRun)
    }

    func conversation(_ raw: String) async throws -> String {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = GrannyError(code: "target_not_found", message: "No matching Conversation.",
                                  exitCode: .notFound, retrySafe: true)
        guard !query.isEmpty else { throw missing }
        if query.contains(";"), let indexed = readEngine as? any WriteConversationLookup {
            guard let chat = try await indexed.lookupConversation(query) else { throw missing }
            return chat.id
        }
        let chats = try await readEngine.listConversations()
        if chats.contains(where: { $0.id == query }) { return query }
        guard !query.contains(";") else { throw missing }
        let handles: [String]
        if MessagesHandle.looksLikeHandle(query) {
            handles = [query]
        } else {
            let card = try contactResolver.resolveByName(query)
            handles = card.phoneHandles + card.emailHandles
        }
        let normalized = Set(handles.map(SQLiteChatStore.normalizedHandle))
        let matches = chats.filter { chat in
            let peers = chat.participants.filter { !$0.isSelf }
            return chat.type == "single" && peers.count == 1 && peers.contains {
                normalized.contains(SQLiteChatStore.normalizedHandle($0.handle))
            }
        }
        guard let match = matches.first else { throw missing }
        guard matches.count == 1 else {
            throw GrannyError(code: "ambiguous_target", message: "Multiple Conversations match.",
                             exitCode: .ambiguousTarget, retrySafe: true, hint: "Choose one Conversation ID.",
                             candidates: matches.map { .init(id: $0.id, displayName: $0.title ?? $0.id) })
        }
        return match.id
    }

    func cleanup(_ target: String, enabled: Bool?) async -> (marked: Bool, warning: String?) {
        guard enabled ?? config.messages.autoMarkRead else { return (false, nil) }
        do {
            guard try await writeEngine.isConversationUnread(conversationId: target) else { return (false, nil) }
            try requireUnlocked()
            try await writeEngine.sendReadReceipt(conversationId: target)
            if try await writeEngine.isConversationUnread(conversationId: target) {
                return (false, "Conversation remains unread after cleanup.")
            }
            return (true, nil)
        } catch {
            return (false, "Read receipt cleanup failed: \(error.localizedDescription)")
        }
    }

    func single(
        _ meta: GrannyMeta, target raw: String, message: String? = nil, cleanupEnabled: Bool? = nil,
        dispatch: (String) async throws -> Void
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        let target = try await conversation(raw)
        if meta.dryRun {
            return .init(meta: meta, results: [.init(conversationId: target, status: "dry_run",
                                                     targetMessageId: message, hint: "Would run \(meta.command).")])
        }
        try requireUnlocked()
        do {
            try await dispatch(target)
        } catch {
            return .init(meta: meta, results: [uncertain(meta, target, message, error)],
                         exitCode: .runtimeOrUncertainFailure)
        }
        let result = await cleanup(target, enabled: cleanupEnabled ?? false)
        return .init(meta: meta, results: [.init(conversationId: target, status: "verified", targetMessageId: message,
                                                 markedRead: cleanupEnabled.map { _ in result.marked },
                                                 warning: result.warning)])
    }

    private func uncertain(_ meta: GrannyMeta, _ target: String, _ message: String?, _ error: Error)
        -> WriteReceiptItem {
        let verb = meta.command.split(separator: " ").last ?? "write"
        let warning = "\(verb.replacingOccurrences(of: "-", with: "_"))_unconfirmed"
        let detail = error.localizedDescription
        return .init(conversationId: target, status: "uncertain", retrySafe: false, targetMessageId: message,
                     warning: warning, hint: "Check the Conversation before retrying.",
                     nextCommand: "granny messages thread \(target)",
                     error: .init(code: (error as? GrannyError)?.code ?? warning, message: detail))
    }

    func batch(
        _ verb: String, _ options: MessagesBatchTargetOptions, dispatch: (String) async throws -> WriteReceiptItem
    ) async throws -> MessagesWriteOutput<WriteReceiptItem> {
        guard !options.targets.isEmpty else {
            throw GrannyError(code: "usage_error", message: "Specify at least one target.", exitCode: .usageError)
        }
        let meta = metadata(verb, dryRun: options.dryRun)
        if !meta.dryRun { try requireUnlocked() }
        var receipts: [WriteReceiptItem] = []
        var code = GrannyExitCode.success
        for raw in options.targets {
            do {
                let target = try await conversation(raw)
                if meta.dryRun {
                    receipts.append(.init(conversationId: target, status: "dry_run",
                                          hint: "Would run \(meta.command)."))
                    continue
                }
                try requireUnlocked()
                let receipt: WriteReceiptItem
                do {
                    receipt = try await dispatch(target)
                } catch {
                    receipt = uncertain(meta, target, nil, error)
                }
                receipts.append(receipt)
                if receipt.status == "uncertain" { code = .runtimeOrUncertainFailure }
            } catch {
                let failure = error as? GrannyError ?? GrannyError(code: "lookup_failed",
                                                                   message: error.localizedDescription)
                receipts.append(.init(conversationId: raw, status: "failed", retrySafe: failure.retrySafe,
                                      hint: failure.hint, error: .init(code: failure.code, message: failure.message)))
                if code == .success { code = failure.exitCode }
            }
        }
        return .init(meta: meta, results: receipts, exitCode: code)
    }
}
