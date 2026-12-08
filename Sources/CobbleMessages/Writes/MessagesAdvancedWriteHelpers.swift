import Foundation
import SmithCore
import SmithIdentity

extension MessagesAdvancedWriteService {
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

    public static func reactionKey(_ value: String) throws -> String {
        let lower = value.lowercased()
        if lower == "sticker" {
            throw unsupportedSIPOnError(feature: "Sticker reactions")
        }
        // Messages shows these tapbacks as "love" and "haha"; accept the words people actually use.
        let named = ["love": "heart", "haha": "laugh"][lower] ?? lower
        if ["heart", "like", "dislike", "laugh", "emphasize", "question"].contains(named) { return named }
        let scalars = value.unicodeScalars
        // ASCII digits, # and * have the emoji property only as bases for keycap sequences.
        let emoji = scalars.contains { $0.properties.isEmoji && !$0.isASCII }
        let keycapBase = scalars.first.map { "0123456789#*".unicodeScalars.contains($0) } ?? false
        let keycap = keycapBase && scalars.contains("\u{20E3}")
        guard value.count == 1, emoji || keycap else {
            throw SmithError(code: "usage_error", message: "Specify a tapback name or one emoji.",
                             exitCode: .usageError)
        }
        return value
    }

    func checkLatest(_ target: String, after anchor: String) async throws {
        let unseen = try await writeEngine.newestIncomingMessages(conversationId: target, afterMessageId: anchor)
        guard unseen.isEmpty else {
            throw SmithError(code: "new_messages_arrived", message: "New incoming Messages arrived.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true,
                             hint: "Read the new Messages before replying.", newMessages: unseen)
        }
    }

    func requireUnlocked() throws {
        if runtime.isScreenLocked() { throw MessagesWriteShared.screenLockedError() }
    }

    /// Run before each Messages action: a target abandoned by its batch timeout must not start another one.
    func readyForAction() throws {
        try Task.checkCancellation()
        try requireUnlocked()
    }

    func metadata(_ verb: String, dryRun: Bool?) -> MessagesWriteMeta {
        .init(command: "messages \(verb)", dryRun: dryRun ?? config.messages.defaultDryRun)
    }

    func conversation(_ raw: String) async throws -> String {
        try await MessagesWriteShared.resolveConversationTarget(
            raw, readEngine: readEngine, contactResolver: contactResolver
        )
    }

    func cleanup(_ target: String, enabled: Bool?) async -> (marked: Bool, warning: String?) {
        await MessagesWriteShared.clearUnreadIfNeeded(
            target: target, enabled: enabled, autoMarkRead: config.messages.autoMarkRead,
            writeEngine: writeEngine, runtime: runtime
        )
    }

    func single(
        _ meta: MessagesWriteMeta, target raw: String, message: String? = nil, cleanupEnabled: Bool? = nil,
        dispatch: (String) async throws -> Void
    ) async throws -> MessagesWritePage {
        let target = try await conversation(raw)
        if let message {
            guard let found = try await writeEngine.lookupMessage(conversationId: target, messageId: message),
                  found.threadId == target else {
                throw SmithError(code: "message_not_found", message: "Message missing from Conversation.",
                                  exitCode: .notFound, retrySafe: true)
            }
        }
        if meta.dryRun {
            return .init(meta: meta, results: [.init(conversationId: target, status: "dry_run",
                                                     targetMessageId: message, hint: "Would run \(meta.command).")])
        }
        try requireUnlocked()
        do {
            try await dispatch(target)
        } catch {
            if MessagesWriteShared.isPreDispatchPermissionOrGuard(error) { throw error }
            return .init(meta: meta, results: [uncertain(meta, target, message, error)],
                         partialFailure: true)
        }
        let result = await cleanup(target, enabled: cleanupEnabled ?? false)
        return .init(meta: meta, results: [.init(conversationId: target, status: "verified", targetMessageId: message,
                                                 markedRead: cleanupEnabled.map { _ in result.marked },
                                                 warning: result.warning)])
    }

    private func uncertain(_ meta: MessagesWriteMeta, _ target: String, _ message: String?, _ error: Error)
        -> WriteReceiptItem {
        let verb = meta.command.split(separator: " ").last ?? "write"
        let warning = "\(verb.replacingOccurrences(of: "-", with: "_"))_unconfirmed"
        let detail = Self.describeError(error)
        return .init(conversationId: target, status: "uncertain", retrySafe: false, targetMessageId: message,
                     warning: warning, hint: "Check the Conversation before retrying.",
                     nextCommand: MessagesFormatting.threadCommand(for: target),
                     error: .init(code: (error as? SmithError)?.code ?? warning, message: detail))
    }

    static func describeError(_ error: Error) -> String {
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

    func batch(
        _ verb: String, _ options: MessagesBatchTargetOptions,
        dispatch: @escaping @Sendable (String) async throws -> WriteReceiptItem
    ) async throws -> MessagesWritePage {
        guard !options.targets.isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify at least one target.", exitCode: .usageError)
        }
        let meta = metadata(verb, dryRun: options.dryRun)
        if !meta.dryRun { try requireUnlocked() }
        var receipts: [WriteReceiptItem] = []
        var partial = false
        for raw in options.targets {
            if Task.isCancelled { break }
            do {
                let receipt = try await timedTarget {
                    let target = try await conversation(raw)
                    if meta.dryRun {
                        return .init(conversationId: target, status: "dry_run", hint: "Would run \(meta.command).")
                    }
                    try readyForAction()
                    do {
                        return try await dispatch(target)
                    } catch {
                        if MessagesWriteShared.isPreDispatchPermissionOrGuard(error) { throw error }
                        return uncertain(meta, target, nil, error)
                    }
                }
                receipts.append(receipt)
                if receipt.status == "uncertain" { partial = true }
            } catch {
                let failure = error as? SmithError ?? SmithError(code: "lookup_failed",
                                                                   message: error.localizedDescription)
                receipts.append(.init(
                    conversationId: raw, status: "failed", retrySafe: failure.retrySafe, hint: failure.hint,
                    error: .init(code: failure.code, message: failure.message), candidates: failure.candidates
                ))
                partial = true
            }
        }
        return .init(meta: meta, results: receipts, partialFailure: partial)
    }

    // A structured task group would join a wedged SDK call before returning its timeout.
    private func timedTarget(_ operation: @escaping @Sendable () async throws -> WriteReceiptItem)
        async throws -> WriteReceiptItem {
        let (results, completion) = AsyncStream<Result<WriteReceiptItem, Error>>.makeStream()
        let work = Task {
            do { completion.yield(.success(try await operation())) } catch { completion.yield(.failure(error)) }
        }
        let timer = Task {
            try await Task.sleep(for: batchTargetTimeout)
            completion.yield(.failure(SmithError(code: "target_timeout", message: "Target timed out.",
                                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)))
        }
        defer {
            work.cancel()
            timer.cancel()
            completion.finish()
        }
        for await result in results { return try result.get() }
        throw CancellationError()
    }
}
