import Foundation
import SmithCore
import SmithIdentity

/// The one Messages write service: resolves targets, guards dispatch, and turns verified, skipped or
/// uncertain engine results into Write Receipts. Every method runs on the Messages Write Lane.
public final class MessagesWriteService: Sendable {
    let writeEngine: any MessagesWriteEngine
    let readEngine: any MessagesReadEngine
    let contactResolver: ContactResolver
    let isScreenLocked: @Sendable () -> Bool
    let config: SmithConfig

    init(
        writeEngine: any MessagesWriteEngine,
        readEngine: any MessagesReadEngine,
        contactResolver: ContactResolver = ContactResolver(),
        isScreenLocked: @escaping @Sendable () -> Bool = MessagesHostCoordinator.isScreenLocked,
        config: SmithConfig = .default
    ) {
        self.writeEngine = writeEngine
        self.readEngine = readEngine
        self.contactResolver = contactResolver
        self.isScreenLocked = isScreenLocked
        self.config = config
    }

    struct SendItem: Sendable {
        let text: String?
        let file: String?
        var kind: String { file == nil ? "text" : "file" }
    }

    public static func validateSend(_ options: MessagesSendOptions) throws {
        try requireConversationID(options.target)
        if let replyTo = options.replyTo { try requireMessage(replyTo) }
        _ = try items(for: options)
    }

    static func items(for options: MessagesSendOptions) throws -> [SendItem] {
        var items: [SendItem] = []
        if let path = options.filePath {
            try requireRegularReadableFile(path)
            items.append(SendItem(text: nil, file: path))
        }
        for text in options.texts {
            try requireText(text)
            items.append(SendItem(text: text, file: nil))
        }
        guard !items.isEmpty else {
            throw SmithError(code: "usage_error", message: "Provide --file or nonempty --text.", exitCode: .usageError)
        }
        return items
    }

    /// Explicit phone or email Handles only (names resolve on the read side first), each distinct once normalized.
    public static func validateCreation(_ options: MessagesNewOptions, normalize: (String) -> String) throws
        -> [String] {
        guard !options.recipients.isEmpty else {
            throw SmithError(code: "usage_error", message: "Provide --to and --text.", exitCode: .usageError)
        }
        try requireText(options.text)
        var handles: [String] = []
        for raw in options.recipients {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard HandleKeys.looksLikeHandle(value) else {
                throw SmithError(code: "invalid_recipient", message: "--to takes a phone number or email Handle.",
                                 exitCode: .usageError,
                                 hint: "Find the Handle with cobble messages list --with NAME or cobble contacts.")
            }
            let handle = normalize(value)
            guard !handles.contains(handle) else {
                throw SmithError(code: "duplicate_recipient", message: "A recipient is listed twice.",
                                 exitCode: .usageError)
            }
            handles.append(handle)
        }
        return handles
    }

    /// The exact six classic tapback keys or one neutral Unicode emoji, so dispatch, `chat.db` proof and
    /// receipts stay literal. Skin-tone modifiers (`U+1F3FB...U+1F3FF`) and stickers refuse with exit `2`.
    public static func reactionKey(_ value: String) throws -> String {
        let lower = value.lowercased()
        if lower == "sticker" {
            throw SmithError(code: "unsupported_reaction", message: "Sticker Reactions are not supported.",
                             exitCode: .usageError, hint: "Use a tapback name or one emoji.")
        }
        if ReactionStorageKey.classicKeys.contains(lower) { return lower }
        let scalars = value.unicodeScalars
        let modifiers = UInt32(0x1F3FB)...UInt32(0x1F3FF)
        if scalars.contains(where: { modifiers.contains($0.value) }) {
            let neutral = String(String.UnicodeScalarView(scalars.filter { !modifiers.contains($0.value) }))
            throw SmithError(code: "unsupported_reaction_modifier", message: "Skin-tone reactions are not supported.",
                             exitCode: .usageError, hint: "Use the neutral emoji \(neutral) instead.")
        }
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

    /// Sends the file first, then each text in order, to one exact Conversation. With `--reply-to` every item
    /// quotes the same Thread Root, resolved once. `--expect-latest` is checked before each item: before the first
    /// it blocks (exit `4`); after a verified prefix the rest stay `not_sent` (exit `5`). Cleanup runs once, after
    /// every item verified.
    public func send(_ options: MessagesSendOptions) async throws -> MessagesWritePage {
        try Self.validateSend(options)
        let items = try Self.items(for: options)
        let target = try await conversation(options.target)
        let root = try await options.replyTo.asyncMap { replyTo -> String in
            let message = try await member(replyTo, in: target)
            return message.linkedMessageId ?? message.id
        }
        try requireUnlocked()
        let page = try await sendItems(items, to: target, replyTo: options.replyTo, root: root,
                                       expectLatest: options.expectLatest)
        return await withCleanup(page, target: target, enabled: options.markRead ?? config.messages.autoMarkRead)
    }

    func sendItems(
        _ items: [SendItem], to target: String, replyTo: String? = nil, root: String? = nil,
        expectLatest: String? = nil, created: Bool? = nil
    ) async throws -> MessagesWritePage {
        try await sequential(items, independent: false, describe: { (target, $0.kind) },
                             warning: "send_unconfirmed", run: { item in
            try self.requireUnlocked()
            if let expectLatest { try await self.checkLatest(target, after: expectLatest) }
            let outcome: EngineSendOutcome
            do {
                outcome = try await self.writeEngine.sendMessage(
                    conversationId: target, text: item.text, filePath: item.file, quotedMessageId: root
                )
            } catch where !MessagesWriteShared.isPreDispatch(error) {
                outcome = .uncertain(warning: "send_unconfirmed", detail: MessagesWriteShared.describeError(error))
            }
            let receipt = WriteReceiptItem(conversationId: target, status: "verified", targetMessageId: replyTo,
                                           threadRootId: root, created: created, itemKind: item.kind)
            switch outcome {
            case let .verified(messageId, linked) where root == nil || linked == root:
                return receipt.verified(sentMessageId: messageId)
            case let .verified(messageId, _):
                return receipt.uncertain(sentMessageId: messageId, warning: "reply_thread_mismatch",
                                         hint: "The sent item is attached to a different Thread Root.")
            case let .uncertain(messageId, warning, detail):
                return receipt.uncertain(sentMessageId: messageId, warning: warning, hint: detail)
            }
        })
    }

    /// Runs read cleanup once after every item verified and records its separate outcome on the final receipt.
    /// A cleanup that was attempted and failed exits `5` while the primary receipts stay `verified`.
    func withCleanup(_ page: MessagesWritePage, target: String, enabled: Bool) async -> MessagesWritePage {
        guard enabled, !page.hasBatchPartialFailure, let last = page.results.last else { return page }
        let result = await cleanup(target, enabled: true)
        guard result.marked || result.warning != nil else { return page }
        let updated = last.withCleanup(markedRead: result.marked, warning: result.warning)
        return .receipts(page.results.dropLast() + [updated], partialFailure: result.warning != nil)
    }

    public func createConversation(_ options: MessagesNewOptions) async throws -> MessagesWritePage {
        let handles = try Self.validateCreation(options, normalize: contactResolver.normalizeHandle)
        try requireUnlocked()
        let before = try await writeEngine.matchingConversations(normalizedHandles: Set(handles))
        let existing = before.filter { handles.count == 1 ? $0.isDirect : !$0.isDirect }
        if existing.count > 1 {
            throw MessagesWriteShared.ambiguous(existing.map {
                SmithCandidate(id: $0.conversationId, displayName: $0.conversationId, handles: handles)
            }, hint: "Several Conversations have exactly these members; send to one ID with cobble messages send.")
        }
        if handles.count == 1, let direct = existing.first {
            // A unique existing 1:1 Conversation is an ordinary verified send, never a creation.
            let page = try await sendItems([SendItem(text: options.text, file: nil)], to: direct.conversationId,
                                           created: false)
            return await withCleanup(page, target: direct.conversationId,
                                     enabled: options.markRead ?? config.messages.autoMarkRead)
        }
        try requireUnlocked()
        let outcome: EngineCreateThreadOutcome
        do {
            outcome = try await writeEngine.createThread(handles: handles, text: options.text)
        } catch where !MessagesWriteShared.isPreDispatch(error) {
            return Self.unconfirmedCreation(conversationId: nil, handles: handles,
                                            hint: MessagesWriteShared.describeError(error))
        }
        return await finalizeCreation(outcome, handles: handles, before: before, options: options)
    }
}

extension MessagesWriteService {
    /// Refuses failed, pending or indeterminate Messages from the looked-up snapshot (no second read), because
    /// Messages would only delete them locally; then the engine proves the exact part was retracted.
    public func unsend(_ options: MessagesUnsendOptions) async throws -> MessagesWritePage {
        try Self.requireMessage(options.messageId)
        return try await single(target: options.target, message: options.messageId,
                                warning: "unsend_unconfirmed") { target, message in
            if message?.isErrored == true || message?.sendStatus == .failed {
                throw SmithError(code: "cannot_unsend_failed_message",
                                 message: "Cannot unsend a failed Message; Messages would only delete it locally.",
                                 exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            if message.map({ [.pending, .indeterminate].contains($0.sendStatus) }) ?? true {
                throw SmithError(code: "cannot_unsend_pending_message",
                                 message: "Cannot unsend a Message that has not finished sending.",
                                 exitCode: .permissionOrGuardBlocked, retrySafe: true,
                                 hint: "Wait for delivery, then retry.")
            }
            try self.requireUnlocked()
            try await self.writeEngine.unsend(conversationId: target, messageId: options.messageId)
            return .applied
        }
    }

    /// Runs items one at a time on the Write Lane. Each item ends verified, `failed` (its target never resolved)
    /// or uncertain. A pre-dispatch guard (exit `4`) before anything ran rethrows; after an earlier item it leaves
    /// this and every later item `not_sent`. An uncertain item (including the first) stops dispatch and marks
    /// untouched items `not_sent` (`retrySafe: true`), exiting `5`. `independent` items (`update` IDs) continue
    /// past a `failed` one; the ordered items of one `send` stop there.
    func sequential<Item: Sendable>(
        _ items: [Item], independent: Bool, describe: (Item) -> (conversationId: String, kind: String?),
        warning: String, run: (Item) async throws -> WriteReceiptItem
    ) async throws -> MessagesWritePage {
        var receipts: [WriteReceiptItem] = []
        func stop(at index: Int, reason: SmithError? = nil) -> MessagesWritePage {
            let untouched = items[index...].map { item in
                let (conversationId, kind) = describe(item)
                return WriteReceiptItem(conversationId: conversationId, status: "not_sent", retrySafe: true,
                                        warning: reason?.code, hint: reason.map { $0.remediation ?? $0.message },
                                        itemKind: kind)
            }
            return .receipts(receipts + untouched, partialFailure: true)
        }
        for (index, item) in items.enumerated() {
            if Task.isCancelled {
                if receipts.isEmpty { throw CancellationError() }
                return stop(at: index)
            }
            do {
                let receipt = try await run(item)
                receipts.append(receipt)
                if receipt.status == "uncertain" { return stop(at: index + 1) }
            } catch let error as SmithError where MessagesWriteShared.isTargetLevel(error) {
                if !independent && receipts.isEmpty { throw error }
                receipts.append(.init(conversationId: describe(item).conversationId, status: "failed",
                                      retrySafe: error.retrySafe, hint: error.hint,
                                      itemKind: describe(item).kind,
                                      error: .init(code: error.code, message: error.message),
                                      candidates: error.candidates))
                if !independent { return stop(at: index + 1, reason: error) }
            } catch let error as SmithError where error.exitCode == .permissionOrGuardBlocked {
                if receipts.isEmpty { throw error }
                return stop(at: index, reason: error)
            } catch {
                let (conversationId, kind) = describe(item)
                receipts.append(.init(conversationId: conversationId, status: "uncertain", retrySafe: false,
                                      warning: warning, hint: MessagesWriteShared.describeError(error),
                                      nextCommand: MessagesFormatting.getCommand(for: conversationId),
                                      itemKind: kind))
                return stop(at: index + 1)
            }
        }
        return .receipts(receipts, partialFailure: receipts.contains { $0.status != "verified" })
    }

    /// Skips an already unread Conversation, marks a read one unread, and refuses one with no incoming row,
    /// whose unread state Messages cannot show.
    func markUnread(_ target: String) async throws -> WriteReceiptItem {
        let receipt = WriteReceiptItem(conversationId: target, status: "verified", read: false)
        switch try await writeEngine.readObservation(conversationId: target) {
        case .unread:
            return receipt.with(hint: "Already unread; nothing was sent.")
        case .noIncomingRows:
            throw SmithError(code: "cannot_verify_unread_state",
                             message: "Messages cannot show unread state without an incoming Message.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true,
                             hint: "Only Conversations with an incoming Message can be marked unread.")
        case .read:
            try requireUnlocked()
            try await writeEngine.markAsUnread(conversationId: target)
            return receipt
        }
    }

    /// Makes an offloaded attachment local. Already-local parts return at once without touching Messages
    /// (`downloaded: false`, even while locked or without Accessibility); otherwise Messages downloads the part
    /// and every attachment captured before dispatch must become a readable regular file.
    public func loadAttachment(_ options: MessagesLoadAttachmentOptions) async throws -> MessagesWritePage {
        try Self.requireMessage(options.messageId)
        let target = try await conversation(options.target)
        let joined = try await writeEngine.conversationIds(containingMessage: options.messageId)
        guard joined.contains(target) else { throw MessagesWriteShared.messageNotFound() }
        guard joined.count == 1 else {
            throw SmithError(code: "ambiguous_message_membership",
                             message: "The Message belongs to more than one Conversation.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true,
                             hint: "Messages would open the first Conversation; download it in Messages instead.")
        }
        let message = try await member(options.messageId, in: target)
        guard !message.attachments.isEmpty else {
            throw SmithError(code: "no_attachments", message: "The Message has no attachments.", exitCode: .usageError)
        }
        let expected = Set(message.attachments.filter(MessagesWriteShared.isDownloadable).map(\.id))
        guard !expected.isEmpty else {
            throw SmithError(code: "no_downloadable_attachments", message: "The Message has no downloadable file.",
                             exitCode: .usageError, hint: "Plugin content such as Digital Touch stays in Messages.")
        }
        let receipt = WriteReceiptItem(conversationId: target, status: "verified", targetMessageId: message.id)
        if let ready = MessagesWriteShared.readyAttachments(message.attachments, expected: expected) {
            return .receipts([receipt.loaded(ready, downloaded: false)])
        }
        try requireUnlocked()
        var dispatchError: (any Error)?
        do {
            try await writeEngine.loadAttachment(conversationId: target, messageId: message.id)
        } catch where MessagesWriteShared.isPreDispatch(error) {
            throw error
        } catch {
            // Beeper can fail on a sibling part of the same base row; verify our exact expected part on disk.
            dispatchError = error
        }
        return await awaitLoadedAttachments(
            target: target, messageId: message.id, expected: expected, receipt: receipt, dispatchError: dispatchError
        )
    }

    private func awaitLoadedAttachments(
        target: String, messageId: String, expected: Set<String>, receipt: WriteReceiptItem,
        dispatchError: (any Error)?
    ) async -> MessagesWritePage {
        let attempts = dispatchError == nil ? 10 : 3
        do {
            for attempt in 0..<attempts {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(200)) }
                let reread = try await writeEngine.lookupMessage(conversationId: target, messageId: messageId)
                if reread != nil,
                   let ready = MessagesWriteShared.readyAttachments(reread?.attachments ?? [], expected: expected) {
                    return .receipts([receipt.loaded(ready, downloaded: true)])
                }
            }
            let hint = dispatchError.map(MessagesWriteShared.describeError)
                ?? "The attachment did not become a readable file in time."
            return .receipts([receipt.uncertain(warning: "load_attachment_unconfirmed", hint: hint)],
                             partialFailure: true)
        } catch {
            let hint = dispatchError.map(MessagesWriteShared.describeError) ?? MessagesWriteShared.describeError(error)
            return .receipts([receipt.uncertain(warning: "load_attachment_unconfirmed", hint: hint)],
                             partialFailure: true)
        }
    }
}

extension MessagesWriteService {
    /// Proves a creation: the Conversation whose full participant set equals `handles` gained one new outgoing
    /// Message with the requested text. Anything unprovable is an Uncertain Write.
    func finalizeCreation(
        _ outcome: EngineCreateThreadOutcome, handles ordered: [String], before: [ParticipantConversationSnapshot],
        options: MessagesNewOptions
    ) async -> MessagesWritePage {
        let handles = Set(ordered)
        let expectedId: String?
        var match: ParticipantConversationSnapshot?
        switch outcome {
        case let .conversation(conversationId, sentMessageId):
            expectedId = conversationId
            match = sentMessageId.map { .init(conversationId: conversationId, latestMessageId: $0) }
        case .acceptedWithoutId:
            expectedId = nil
        }
        if match == nil {
            match = try? await settle(handles: handles, before: before, expectedConversationId: expectedId)
        }
        guard let match, let sentId = match.latestMessageId,
              (try? await writeEngine.matchingConversations(normalizedHandles: handles))?
                  .contains(where: { $0.conversationId == match.conversationId }) == true else {
            return Self.unconfirmedCreation(conversationId: expectedId, handles: ordered,
                                            hint: "Check the Conversations with these recipients before retrying.")
        }
        let matchesText = (try? await writeEngine.verifyNewMessage(
            conversationId: match.conversationId, messageId: sentId, expectedText: options.text
        )) ?? false
        guard matchesText else {
            return Self.unconfirmedCreation(
                conversationId: match.conversationId, handles: ordered,
                hint: "New outgoing Message did not match requested text; inspect before retrying."
            )
        }
        let page = MessagesWritePage.receipts([.init(
            conversationId: match.conversationId, status: "verified", sentMessageId: sentId,
            created: !before.contains { $0.conversationId == match.conversationId }
        )])
        return await withCleanup(page, target: match.conversationId,
                                 enabled: options.markRead ?? config.messages.autoMarkRead)
    }
}
