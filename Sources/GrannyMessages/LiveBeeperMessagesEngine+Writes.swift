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

        func takeReports() -> String? {
            lock.withLock {
                defer { reports.removeAll() }
                return reports.isEmpty ? nil : reports.joined(separator: "\n")
            }
        }

        func dispose(runtime: LiveWriteHostRuntime) async throws {
            guard let platform = lock.withLock({ platform }), !primary else { return }
            if canRemoveAttachmentDirectory {
                try await platform.dispose()
                return
            }
            // Beeper would erase another process's attachments. Release only our recorded secondary.
            for process in runtime.listMessagesProcesses() where process.isSecondaryMessagesInstance {
                if !runtime.terminateProcess(pid: process.pid) { throw POSIXError(.EBUSY) }
            }
        }

        private var canRemoveAttachmentDirectory: Bool {
            let shared = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("platform-imessage")
            do {
                return try FileManager.default.contentsOfDirectory(atPath: shared.path).isEmpty
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                return true
            } catch {
                return false
            }
        }
    }
}

public final class LiveBeeperMessagesWriteEngine: MessagesWriteEngine, MessagesReadEngine, Sendable {
    private let session: BeeperPlatformSession.WriteSession
    private let store: SQLiteChatStore
    private let runtime: LiveWriteHostRuntime

    public init(primaryInstance: Bool = false, chatStore: SQLiteChatStore = SQLiteChatStore(),
                runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()) {
        let primary = primaryInstance || ProcessInfo.processInfo.environment["GRANNY_MESSAGES_PRIMARY_INSTANCE"] == "1"
        session = .init(primary: primary)
        store = chatStore
        self.runtime = runtime
    }

    public func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        guard (text == nil) != (filePath == nil) else {
            throw GrannyError(code: "invalid_item", message: "Send one text or one file.", exitCode: .usageError)
        }
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        do {
            let result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                        quotedMessageID: quotedMessageId)
            if case let .messages(messages) = result, let sent = messages.first {
                return .verified(messageId: sent.id, linkedMessageId: sent.linkedMessageID)
            }
            return .uncertain(warning: "send_unconfirmed", detail: session.takeReports() ?? "Check the Conversation.")
        } catch {
            return .uncertain(warning: "send_unconfirmed", detail: session.takeReports() ?? error.localizedDescription)
        }
    }

    public func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        do {
            switch try await platform.createThread(userIDs: handles, title: nil, messageText: text) {
            case .thread(let thread):
                // For an existing single chat, Beeper returns its pre-send snapshot.
                return .conversation(conversationId: thread.id, sentMessageId: nil)
            case .boolean:
                return .acceptedWithoutId
            }
        } catch {
            // A thrown UI operation cannot attest that a later database change belongs to this send.
            let detail = session.takeReports() ?? error.localizedDescription
            throw GrannyError(code: "create_thread_unconfirmed", message: detail,
                             exitCode: .runtimeOrUncertainFailure, retrySafe: false)
        }
    }

    public func sendReadReceipt(conversationId: String) async throws {
        let platform = try session.api()
        let finish = beginOperation()
        defer { finish() }
        try await platform.sendReadReceipt(threadID: conversationId)
        if let report = session.takeReports() {
            throw GrannyError(code: "read_receipt_failed", message: report, exitCode: .runtimeOrUncertainFailure)
        }
    }

    private func beginOperation() -> @Sendable () -> Void {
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
        let platform = try session.api()
        var result: [EngineConversationSnapshot] = []
        var pagination: PlatformSDK.PaginationArg?
        while true {
            let page = try await platform.getThreads(folderName: "normal", pagination: pagination)
            result += page.items.map(LiveBeeperMessagesEngine.snapshot(thread:))
            guard page.hasMore, let cursor = page.oldestCursor else { return result }
            pagination = .init(cursor: cursor, direction: .before)
        }
    }

    public func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        try await session.api().getMessages(threadID: conversationId, pagination: nil).items.map {
            LiveBeeperMessagesEngine.snapshot(message: $0, threadId: conversationId)
        }
    }

    public func resolveAttachmentPath(attachmentId: String, srcURL: String?) throws -> AttachmentPathResolution {
        try LiveBeeperMessagesEngine(chatStore: store).resolveAttachmentPath(attachmentId: attachmentId, srcURL: srcURL)
    }
}

// The common GUID path needs one indexed lookup even when the account has thousands of Conversations.
protocol WriteConversationLookup {
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot?
}

extension LiveBeeperMessagesWriteEngine: WriteConversationLookup {
    func lookupConversation(_ identifier: String) async throws -> EngineConversationSnapshot? {
        try await session.api().getThread(threadID: identifier).map(LiveBeeperMessagesEngine.snapshot(thread:))
    }
}
