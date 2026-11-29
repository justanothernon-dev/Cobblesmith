import ApplicationServices
import Foundation
import GrannyCore
import IMessage
import PlatformSDK

extension BeeperPlatformSession {
    /// The write host owns one API. Target resolution uses this same API, so reads inside a write
    /// cannot bootstrap a second singleton or reset Beeper to primary-instance mode.
    final class WriteSession: @unchecked Sendable {
        private let lock = NSLock()
        private var platform: PlatformAPI?
        private var reports: [String] = []
        let primary: Bool

        init(primary: Bool) { self.primary = primary }

        func api() throws -> PlatformAPI {
            try lock.withLock {
                if let platform { return platform }
                let directory = LiveBeeperMessagesEngine.defaultStateDirectory()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                IMessageHost.bootstrapWithOptions(dataDirPath: directory.path, verbose: false,
                                                 useSecondaryInstance: !primary)
                let created = try PlatformAPI(accountID: "granny-messages", reportErrorMessage: { [weak self] message in
                    self?.record(message)
                })
                platform = created
                return created
            }
        }

        private func record(_ message: String) { lock.withLock { reports.append(message) } }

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

        /// Releases our verified secondary Messages instance without invoking `PlatformAPI.dispose()`,
        /// which unconditionally removes `$TMPDIR/platform-imessage` and could race another Beeper process.
        func dispose(runtime: LiveWriteHostRuntime) async throws {
            guard lock.withLock({ platform != nil }), !primary else { return }
            for process in runtime.listMessagesProcesses() where process.isSecondaryMessagesInstance {
                if !runtime.terminateProcess(pid: process.pid) { throw POSIXError(.EBUSY) }
            }
            // Even if writing messages-write-host.json failed during cold launch, catch any child by live parentASN.
            try runtime.terminateCurrentHostSecondaries()
        }
    }
}

public final class LiveBeeperMessagesWriteEngine: MessagesWriteEngine, MessagesReadEngine, Sendable {
    let session: BeeperPlatformSession.WriteSession
    let store: SQLiteChatStore
    let runtime: LiveWriteHostRuntime

    public init(primaryInstance: Bool = false, chatStore: SQLiteChatStore = SQLiteChatStore(),
                runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()) {
        let primary = primaryInstance || ProcessInfo.processInfo.environment["GRANNY_MESSAGES_PRIMARY_INSTANCE"] == "1"
        session = .init(primary: primary)
        store = chatStore
        self.runtime = runtime
    }

    /// Verifies pre-dispatch Accessibility and read-only `chat.db` access before any UI dispatch begins.
    func ensureWritePermissions() throws {
        guard AXIsProcessTrusted() else {
            throw GrannyError(
                code: "accessibility_permission_required",
                message: "Accessibility permission is required to send or update Messages.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "accessibility",
                status: "denied",
                remediation: "Grant Accessibility to Granny.app in System Settings > Privacy & Security.",
                retrySafe: true
            )
        }
        _ = try store.isQueryOnlyEnabled()
    }

    /// Maps pre-dispatch Beeper DB-open errors (such as missing Full Disk Access) to exit-4 permission errors.
    func mapDatabaseError(_ error: any Error) -> any Error {
        if let granny = error as? GrannyError { return granny }
        do {
            _ = try store.isQueryOnlyEnabled()
            return error
        } catch let permissionError as GrannyError where permissionError.exitCode == .permissionOrGuardBlocked {
            return permissionError
        } catch {
            return error
        }
    }

    public func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        guard (text == nil) != (filePath == nil) else {
            throw GrannyError(code: "invalid_item", message: "Send one text or one file.", exitCode: .usageError)
        }
        try ensureWritePermissions()
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        do {
            let result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                        quotedMessageID: quotedMessageId)
            if case let .messages(messages) = result {
                if let matched = Self.matchingSentMessage(
                    in: messages, expectedConversationId: conversationId,
                    expectedText: text, expectedFilePath: filePath, expectedLink: quotedMessageId
                ) {
                    return .verified(messageId: matched.id, linkedMessageId: matched.linkedMessageID)
                }
                let mismatchDetail = session.takeReports()
                    ?? "Sent Message did not match requested Conversation, content, or reply link."
                return .uncertain(messageId: messages.first?.id, warning: "send_mismatch", detail: mismatchDetail)
            }
            return .uncertain(warning: "send_unconfirmed", detail: session.takeReports() ?? "Check the Conversation.")
        } catch {
            // Once UI dispatch has started, any failure (including readback DB errors) is post-dispatch uncertain.
            let detail = session.takeReports() ?? MessagesAdvancedWriteService.describeError(error)
            return .uncertain(warning: "send_unconfirmed", detail: detail)
        }
    }

    static func matchingSentMessage(
        in messages: [PlatformSDK.Message],
        expectedConversationId: String? = nil,
        expectedText: String?,
        expectedFilePath: String?,
        expectedLink: String?
    ) -> PlatformSDK.Message? {
        let expectedFile = expectedFilePath.map(Self.fileExpectation(path:))
        return messages.first { message in
            guard message.isSender != false,
                  message.isErrored != true,
                  message.sendStatus?.status != .pending else { return false }
            if let expectedConversationId, let actualThread = message.threadID, actualThread != expectedConversationId {
                return false
            }
            if expectedLink == nil, message.linkedMessageID != nil { return false }
            if let expectedText {
                let actual = message.text?.trimmingCharacters(in: .whitespacesAndNewlines)
                let wanted = expectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard actual == wanted else { return false }
            }
            if let expectedFile {
                let attachments = message.attachments ?? []
                guard !attachments.isEmpty else { return false }
                let matchedAttachment = attachments.contains { attachment in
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
                guard matchedAttachment else { return false }
            }
            return true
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
            let detail = session.takeReports() ?? error.localizedDescription
            throw GrannyError(code: "create_thread_unconfirmed", message: detail,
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
            throw GrannyError(code: "read_receipt_failed", message: report, exitCode: .runtimeOrUncertainFailure)
        }
    }

    func beginOperation() -> @Sendable () -> Void {
        _ = session.takeReports()
        if session.primary { return {} }
        return runtime.trackSecondaryLaunches()
    }

    public func isConversationUnread(conversationId: String) async throws -> Bool {
        try store.isConversationUnread(conversationId: conversationId)
    }

    public func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [GrannyErrorMessagePreview] {
        let anchor = messageGUID(fromID: afterMessageId)
        return try store.newestIncomingMessages(conversationId: conversationId, afterMessageId: anchor)
    }

    public func matchingConversations(normalizedHandles: Set<String>) async throws
        -> [ParticipantConversationSnapshot] {
        try store.matchingConversations(normalizedHandles: normalizedHandles)
    }

    public func dispose() async throws { try await session.dispose(runtime: runtime) }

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
        return Self.matchingSentMessage(
            in: [sent], expectedConversationId: conversationId,
            expectedText: expectedText, expectedFilePath: nil, expectedLink: nil
        ) != nil
    }
}
