import ApplicationServices
import Foundation
import SmithCore
import IMessage
import PlatformSDK

extension BeeperPlatformSession {
    /// Per-write diagnostics. Reads, previews, writes and the event watcher use the same platform API.
    final class WriteSession: @unchecked Sendable {
        private let lock = NSLock()
        private var reports: [String] = []
        private var primaryMode: Bool
        private var usedPrimary = false
        var primary: Bool { lock.withLock { primaryMode } }

        init(primary: Bool) { primaryMode = primary }

        func api() throws -> PlatformAPI {
            try BeeperPlatformSession.shared.api(stateDirectory: LiveBeeperMessagesEngine.defaultStateDirectory())
        }

        func select(primary: Bool, runtime: LiveWriteHostRuntime) throws {
            // Beeper 0.26.2 retains its primary controller while the app runs. Changing only its mode flag
            // would send the next secondary operation to the user's primary window.
            if !primary && lock.withLock({ usedPrimary }) && runtime.hasRunningPrimaryMessages {
                throw SmithError(code: "primary_controller_in_use",
                                 message: "Beeper may still hold the primary Messages controller.",
                                 exitCode: .permissionOrGuardBlocked, retrySafe: true,
                                 hint: "Run cobble stop-host before the next secondary write.")
            }
            lock.withLock {
                primaryMode = primary
                if !primary { usedPrimary = false }
            }
            applyMode()
        }

        func applyMode() {
            let useSecondary = !primary
            if IMessageHost.useSecondaryMessagesInstance != useSecondary {
                IMessageHost.useSecondaryMessagesInstance = useSecondary
            }
        }

        func beginReports() {
            lock.withLock {
                usedPrimary = usedPrimary || primaryMode
                reports.removeAll()
            }
            BeeperPlatformSession.shared.setWriteObserver { [weak self] message in
                self?.lock.withLock { self?.reports.append(message) }
            }
        }

        func takeReportList() -> [String] {
            lock.withLock {
                defer { reports.removeAll() }
                return reports
            }
        }

        func takeReports() -> String? {
            let entries = takeReportList()
            return entries.isEmpty ? nil : entries.joined(separator: "\n")
        }
    }
}

public final class LiveBeeperMessagesWriteEngine: MessagesWriteEngine, MessagesReadEngine, Sendable {
    let session: BeeperPlatformSession.WriteSession
    let store: SQLiteChatStore
    let runtime: LiveWriteHostRuntime

    public init(primaryInstance: Bool = false, chatStore: SQLiteChatStore = SQLiteChatStore(),
                runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()) {
        let primary = primaryInstance || ProcessInfo.processInfo.environment["COBBLE_MESSAGES_PRIMARY_INSTANCE"] == "1"
        session = .init(primary: primary)
        store = chatStore
        self.runtime = runtime
    }

    /// Verifies pre-dispatch Accessibility and read-only `chat.db` access before any UI dispatch begins.
    func ensureWritePermissions() throws {
        guard AXIsProcessTrusted() else {
            throw SmithError(
                code: "accessibility_permission_required",
                message: "Accessibility permission is required to send or update Messages.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "accessibility",
                status: "denied",
                remediation: "Grant Accessibility to Cobblesmith.app in System Settings > Privacy & Security.",
                retrySafe: true
            )
        }
        _ = try store.isQueryOnlyEnabled()
    }

    /// Maps pre-dispatch Beeper DB-open errors (such as missing Full Disk Access) to exit-4 permission errors.
    func mapDatabaseError(_ error: any Error) -> any Error {
        if let smithError = error as? SmithError { return smithError }
        do {
            _ = try store.isQueryOnlyEnabled()
            return error
        } catch let permissionError as SmithError where permissionError.exitCode == .permissionOrGuardBlocked {
            return permissionError
        } catch {
            return error
        }
    }

    public func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        guard (text == nil) != (filePath == nil) else {
            throw SmithError(code: "invalid_item", message: "Send one text or one file.", exitCode: .usageError)
        }
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        do {
            let result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                        quotedMessageID: quotedMessageId)
            if case let .messages(messages) = result, !messages.isEmpty {
                let expectation = SentMessageExpectation(conversation: conversationId, text: text,
                                                         file: filePath, link: quotedMessageId)
                let readback = try await self.readback(messages, expecting: expectation, platform: platform)
                if let reason = readback.mismatch {
                    return .uncertain(messageId: readback.message?.id, warning: "send_mismatch", detail: reason)
                }
                if let sent = readback.message {
                    return .verified(messageId: sent.id, linkedMessageId: sent.linkedMessageID)
                }
            }
            return .uncertain(warning: "send_unconfirmed", detail: session.takeReports() ?? "Check the Conversation.")
        } catch {
            // Once UI dispatch has started, any failure (including readback DB errors) is post-dispatch uncertain.
            let detail = session.takeReports() ?? MessagesAdvancedWriteService.describeError(error)
            return .uncertain(warning: "send_unconfirmed", detail: detail)
        }
    }

    public func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        do {
            switch try await platform.createThread(userIDs: handles, title: nil, messageText: text) {
            case .thread(let thread):
                // For an existing single chat, Beeper returns its pre-send snapshot; caller must settle-poll.
                return .conversation(conversationId: thread.id, sentMessageId: nil)
            case .boolean:
                return .acceptedWithoutId
            }
        } catch {
            // Post-dispatch failure cannot be treated as retry-safe.
            let detail = session.takeReports() ?? MessagesAdvancedWriteService.describeError(error)
            throw SmithError(code: "create_thread_unconfirmed",
                             message: detail,
                             exitCode: .runtimeOrUncertainFailure, retrySafe: false)
        }
    }

    public func sendReadReceipt(conversationId: String) async throws {
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        try await platform.sendReadReceipt(threadID: conversationId)
        if let report = session.takeReports() {
            throw SmithError(code: "read_receipt_failed", message: report, exitCode: .runtimeOrUncertainFailure)
        }
    }

    /// Matches the send result against the request, re-reading a pending Message until it settles.
    func readback(
        _ messages: [PlatformSDK.Message], expecting expectation: SentMessageExpectation, platform: PlatformAPI
    ) async throws -> (message: PlatformSDK.Message?, mismatch: String?) {
        try await expectation.readback(in: messages, runtime: runtime) {
            try await platform.getMessage(threadID: expectation.conversation, messageID: $0)
        }
    }

    func beginOperation() -> @Sendable () -> Void {
        session.beginReports()
        session.applyMode()
        let finish = session.primary ? nil : runtime.trackSecondaryLaunches()
        return {
            finish?()
            BeeperPlatformSession.shared.setWriteObserver(nil)
        }
    }

    public func isConversationUnread(conversationId: String) async throws -> Bool {
        try store.isConversationUnread(conversationId: conversationId)
    }

    public func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [SmithErrorMessagePreview] {
        let anchor = messageGUID(fromID: afterMessageId)
        return try store.newestIncomingMessages(conversationId: conversationId, afterMessageId: anchor)
    }

    public func matchingConversations(normalizedHandles: Set<String>) async throws
        -> [ParticipantConversationSnapshot] {
        try store.matchingConversations(normalizedHandles: normalizedHandles)
    }

    public func dispose() async throws {
        if !session.primary { try runtime.terminateCurrentHostSecondaries() }
    }

    public func listConversations() async throws -> [EngineConversationSnapshot] {
        do {
            let platform = try session.api()
            var result: [EngineConversationSnapshot] = []
            var pagination: PlatformSDK.PaginationArg?
            while true {
                let page = try await platform.getThreads(folderName: "normal", pagination: pagination)
                result += page.items.map(LiveBeeperMessagesEngine.snapshot(thread:))
                guard page.hasMore, let cursor = page.oldestCursor else { return result }
                pagination = .init(cursor: cursor, direction: .before)
            }
        } catch {
            throw mapDatabaseError(error)
        }
    }

    public func listConversations(matchingIDs ids: Set<String>) async throws -> [EngineConversationSnapshot] {
        guard !ids.isEmpty else { return [] }
        do {
            let platform = try session.api()
            var snapshots: [EngineConversationSnapshot] = []
            for id in ids.sorted() {
                if let thread = try await platform.getThread(threadID: id) {
                    snapshots.append(LiveBeeperMessagesEngine.snapshot(thread: thread))
                }
            }
            return snapshots
        } catch {
            throw mapDatabaseError(error)
        }
    }

    public func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        do {
            return try await session.api().getMessages(threadID: conversationId, pagination: nil).items.map {
                LiveBeeperMessagesEngine.snapshot(message: $0, threadId: conversationId)
            }
        } catch {
            throw mapDatabaseError(error)
        }
    }

    public func resolveAttachmentPath(attachmentId: String, srcURL: String?) throws -> AttachmentPathResolution {
        try LiveBeeperMessagesEngine(chatStore: store).resolveAttachmentPath(attachmentId: attachmentId, srcURL: srcURL)
    }
}

protocol WriteConversationLookup {
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot?
}

extension LiveBeeperMessagesWriteEngine: WriteFullHistoryLookup, MessagesNewMessageContentVerifier {
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        do {
            let thread = try await session.api().getThread(threadID: identifier)
            return thread.map(LiveBeeperMessagesEngine.snapshot(thread:))
        } catch {
            throw mapDatabaseError(error)
        }
    }

    func fullHistoryConversationGuids(matchingHandles handles: Set<String>) throws -> [String] {
        try store.conversationGuids(matchingHandles: handles)
    }

    func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool {
        let platform = try session.api()
        guard let sent = try await platform.getMessage(threadID: conversationId, messageID: messageId) else {
            return false
        }
        return SentMessageExpectation(conversation: conversationId, text: expectedText, file: nil, link: nil)
            .mismatch(sent) == nil
    }
}

struct SentMessageExpectation {
    let conversation: String
    let text: String?
    private let file: FileExpectation?
    let link: String?

    init(conversation: String, text: String?, file: String?, link: String?) {
        self.conversation = conversation
        self.text = text
        self.file = file.map(Self.fileExpectation(path:))
        self.link = link
    }

    static func sameConversation(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let left = lhs.components(separatedBy: ";")
        let right = rhs.components(separatedBy: ";")
        let services = ["any", "iMessage", "SMS"]
        guard left.count == 3, right.count == 3, services.contains(left[0]), services.contains(right[0]),
              !left[2].isEmpty, !right[2].isEmpty, left[1] == right[1] else { return false }
        if left[1] == "+" { return left[2] == right[2] }
        return left[1] == "-" && MessagesHandle.keys(left[2]).first == MessagesHandle.keys(right[2]).first
    }

    func mismatch(_ message: PlatformSDK.Message) -> String? {
        if let reason = contentMismatch(message) { return reason }
        return message.sendStatus?.status == .pending ? "Delivery is pending." : nil
    }

    private func contentMismatch(_ message: PlatformSDK.Message) -> String? {
        if message.isSender == false { return "Readback sender is not self." }
        if message.isErrored == true || [.failPermanent, .failRetriable].contains(message.sendStatus?.status) {
            return "Readback reported a delivery failure."
        }
        if let actual = message.threadID, !Self.sameConversation(actual, conversation) {
            return "Readback conversation differs from the requested conversation."
        }
        if let text, message.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            != text.trimmingCharacters(in: .whitespacesAndNewlines) { return "Readback text differs." }
        if let file, !matchesAttachment(message, file) { return "Readback attachment differs." }
        if message.linkedMessageID != link { return "Readback reply link differs." }
        return nil
    }

    func readback(
        in messages: [PlatformSDK.Message], runtime: any WriteHostRuntime,
        fetch: (String) async throws -> PlatformSDK.Message?
    ) async throws -> (message: PlatformSDK.Message?, mismatch: String?) {
        if let sent = messages.first(where: { mismatch($0) == nil }) { return (sent, nil) }
        guard var pending = messages.first(where: { $0.sendStatus?.status == .pending && contentMismatch($0) == nil })
        else { return (messages.first, messages.first.flatMap(mismatch)) }
        let deadline = ContinuousClock.now + .seconds(4)
        for _ in 0..<20 where ContinuousClock.now < deadline {
            try await runtime.sleep(milliseconds: 200)
            if let updated = try await fetch(pending.id), updated.id == pending.id {
                pending = updated
                if updated.sendStatus?.status != .pending || contentMismatch(updated) != nil {
                    return (updated, mismatch(updated))
                }
            }
        }
        return (pending, mismatch(pending))
    }

    private func matchesAttachment(_ message: PlatformSDK.Message, _ expectedFile: FileExpectation) -> Bool {
        (message.attachments ?? []).contains { attachment in
            let nameMatch = attachment.fileName?.lowercased() == expectedFile.name
            let sizeMatch = expectedFile.size != nil && attachment.fileSize == expectedFile.size
            let stemMatch = attachment.fileName.map {
                URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased()
                    == expectedFile.stem
            } ?? false
            let exactNameAndSize = nameMatch && (
                expectedFile.size == nil || attachment.fileSize == nil
                    || sizeMatch || expectedFile.transcodedType != nil
            )
            let transcodedMedia = expectedFile.transcodedType == attachment.type.rawValue && stemMatch
            return exactNameAndSize || transcodedMedia
        }
    }

    private struct FileExpectation {
        let name: String
        let stem: String
        let size: Int64?
        let transcodedType: String?
    }

    private static let transcodableImageExtensions: Set<String> = [
        "heic", "heif", "png", "jpg", "jpeg", "gif", "webp", "tif", "tiff"
    ]
    private static let transcodableVideoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    private static func fileExpectation(path: String) -> FileExpectation {
        let url = URL(fileURLWithPath: path)
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value
        let ext = url.pathExtension.lowercased()
        let transcodedType: String? = if transcodableImageExtensions.contains(ext) {
            "img"
        } else if transcodableVideoExtensions.contains(ext) {
            "video"
        } else {
            nil
        }
        return FileExpectation(
            name: url.lastPathComponent.lowercased(),
            stem: url.deletingPathExtension().lastPathComponent.lowercased(),
            size: size,
            transcodedType: transcodedType
        )
    }
}
