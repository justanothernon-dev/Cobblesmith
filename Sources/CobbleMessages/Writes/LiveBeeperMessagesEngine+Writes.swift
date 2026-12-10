import Foundation
import SmithCore
import SmithIdentity
import IMessage
import PlatformSDK

extension BeeperPlatformSession {
    /// Collects `reportErrorMessage` text only while one write operation is active. The event watcher reports to
    /// its own observer, so background watcher failures never taint a write's evidence.
    final class WriteSession: @unchecked Sendable {
        private let lock = NSLock()
        private var reports: [String] = []

        func api() throws -> PlatformAPI {
            try BeeperPlatformSession.shared.api(stateDirectory: LiveBeeperMessagesEngine.defaultStateDirectory())
        }

        func beginReports() {
            lock.withLock { reports.removeAll() }
            BeeperPlatformSession.shared.setWriteObserver { [weak self] message in
                self?.lock.withLock { self?.reports.append(message) }
            }
        }

        /// Drains every report; called once terminal evidence decides the write, so recovered retries never count.
        func takeReports() -> String? {
            let entries = lock.withLock {
                defer { reports.removeAll() }
                return reports
            }
            return entries.isEmpty ? nil : entries.map(LiveBeeperMessagesWriteEngine.userFacing).joined(separator: "\n")
        }
    }
}

/// Live `MessagesWriteEngine` on Beeper's hidden secondary `Messages.app`; reads go through the one shared
/// `LiveBeeperMessagesEngine`, never through this type.
public final class LiveBeeperMessagesWriteEngine: MessagesWriteEngine, Sendable {
    let session = BeeperPlatformSession.WriteSession()
    let store: SQLiteChatStore
    let contactResolver: ContactResolver

    public init(chatStore: SQLiteChatStore = SQLiteChatStore(), contactResolver: ContactResolver = ContactResolver()) {
        store = chatStore
        self.contactResolver = contactResolver
    }

    static func accessibilityRequired() -> SmithError {
        SmithError(
            code: "accessibility_permission_required",
            message: "Accessibility permission is required to send or update Messages.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "accessibility",
            status: "denied",
            remediation: "Grant Accessibility to Cobblesmith.app in System Settings > Privacy & Security.",
            retrySafe: true
        )
    }

    /// Starts one UI write: a passive Accessibility status check before any Beeper controller exists (no prompt,
    /// no database open), then report collection scoped to this operation.
    func beginWrite() throws -> (platform: PlatformAPI, finish: @Sendable () -> Void) {
        guard MacPermissions.getAuthStatus(.accessibility) == .authorized else { throw Self.accessibilityRequired() }
        let platform = try session.api()
        session.beginReports()
        return (platform, { BeeperPlatformSession.shared.setWriteObserver(nil) })
    }

    /// Beeper's own Accessibility refusal comes from controller creation, before any UI action.
    static func preDispatch(_ error: any Error) -> SmithError? {
        let text = String(describing: error)
        guard text.contains("does not have"), text.contains(LocalizedStrings.accessibilityPermissionLabel) else {
            return nil
        }
        return accessibilityRequired()
    }

    /// Turns Beeper's parked-window timeout into the one recovery step that works.
    static func userFacing(_ detail: String) -> String {
        guard detail.localizedCaseInsensitiveContains("Timed out verifying parked Messages AX main window") else {
            return detail
        }
        return "Messages could not park its window. Leave full-screen Spaces, then run cobble stop-host "
            + "--restart-messages."
    }

    func detail(_ error: any Error) -> String {
        session.takeReports() ?? Self.userFacing(MessagesWriteShared.describeError(error))
    }

    public func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        guard (text == nil) != (filePath == nil) else {
            throw SmithError(code: "invalid_item", message: "Send one text or one file.", exitCode: .usageError)
        }
        let (platform, finish) = try beginWrite()
        defer { finish() }
        let result: PlatformSDK.MessageSendResult
        do {
            result = try await platform.sendMessage(threadID: conversationId, text: text, filePath: filePath,
                                                    quotedMessageID: quotedMessageId)
        } catch {
            if let refusal = Self.preDispatch(error) { throw refusal }
            return .uncertain(warning: "send_unconfirmed", detail: detail(error))
        }
        guard case let .messages(messages) = result, !messages.isEmpty else {
            return .uncertain(warning: "send_unconfirmed",
                              detail: session.takeReports() ?? "Messages returned no sent Message to verify.")
        }
        let expectation = SentMessageExpectation(conversation: conversationId, text: text, file: filePath,
                                                 link: quotedMessageId)
        let readback: (message: PlatformSDK.Message?, mismatch: String?)
        do {
            readback = try await expectation.readback(in: messages) {
                try await platform.getMessage(threadID: conversationId, messageID: $0)
            }
        } catch {
            return .uncertain(messageId: messages.first?.id, warning: "send_unconfirmed", detail: detail(error))
        }
        let reports = session.takeReports()
        if let sent = readback.message, readback.mismatch == nil {
            return .verified(messageId: sent.id, linkedMessageId: sent.linkedMessageID)
        }
        let wrongRoot = quotedMessageId != nil && readback.message.map { $0.linkedMessageID != quotedMessageId } == true
        return .uncertain(messageId: readback.message?.id,
                          warning: wrongRoot ? "reply_thread_mismatch" : "send_unconfirmed",
                          detail: readback.mismatch ?? reports ?? "Check the Conversation.")
    }

    public func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome {
        let (platform, finish) = try beginWrite()
        defer { finish() }
        do {
            switch try await platform.createThread(userIDs: handles, title: nil, messageText: text) {
            case .thread(let thread):
                // Beeper returns an existing chat's pre-send snapshot; the service proves the send itself.
                return .conversation(conversationId: thread.id, sentMessageId: nil)
            case .boolean:
                return .acceptedWithoutId
            }
        } catch {
            if let refusal = Self.preDispatch(error) { throw refusal }
            throw SmithError(code: "create_thread_unconfirmed", message: detail(error),
                             exitCode: .runtimeOrUncertainFailure, retrySafe: false)
        }
    }

    public func sendReadReceipt(conversationId: String) async throws {
        try await perform { try await $0.sendReadReceipt(threadID: conversationId) }
    }

    public func readObservation(conversationId: String) async throws -> ConversationReadObservation {
        try store.readObservation(conversationId: conversationId)
    }

    public func newestIncomingMessages(conversationId: String, afterMessageId: String) async throws
        -> [SmithErrorMessagePreview] {
        try store.newestIncomingMessages(conversationId: conversationId, afterMessageId: afterMessageId)
    }

    public func matchingConversations(normalizedHandles: Set<String>) async throws
        -> [ParticipantConversationSnapshot] {
        try store.matchingConversations(
            normalizedHandles: normalizedHandles, normalize: contactResolver.normalizeHandle
        )
    }

    public func verifyNewMessage(conversationId: String, messageId: String, expectedText: String) async throws -> Bool {
        let platform = try session.api()
        guard let sent = try await platform.getMessage(threadID: conversationId, messageID: messageId) else {
            return false
        }
        return SentMessageExpectation(conversation: conversationId, text: expectedText, file: nil, link: nil)
            .mismatch(sent) == nil
    }

    /// Runs one UI action; a report Beeper raised during it means the action did not complete cleanly.
    func perform(_ operation: (PlatformAPI) async throws -> Void) async throws {
        let (platform, finish) = try beginWrite()
        defer { finish() }
        do {
            try await operation(platform)
        } catch {
            if let refusal = Self.preDispatch(error) { throw refusal }
            throw SmithError(code: "write_unconfirmed", message: detail(error), exitCode: .runtimeOrUncertainFailure)
        }
        if let report = session.takeReports() {
            throw SmithError(code: "write_unconfirmed", message: report, exitCode: .runtimeOrUncertainFailure)
        }
    }
}

/// What a sent Message must look like in Beeper's readback: self-sent, not failed, in the canonical
/// Conversation, with the requested text or unambiguous file evidence, linked to the exact Thread Root.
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
        if message.isSender != true { return "Readback sender is not self." }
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

    /// Returns at once when a settled match exists; only a matching `.pending` Message is re-read (up to 4 s),
    /// and a pending Message that turns failed is rejected. Two Messages matching one file send are ambiguous.
    func readback(
        in messages: [PlatformSDK.Message],
        fetch: (String) async throws -> PlatformSDK.Message?
    ) async throws -> (message: PlatformSDK.Message?, mismatch: String?) {
        let settled = messages.filter { mismatch($0) == nil }
        if file != nil, settled.count > 1 {
            return (settled.first, "Several sent Messages match this file; identification is ambiguous.")
        }
        if let sent = settled.first { return (sent, nil) }
        guard var pending = messages.first(where: { $0.sendStatus?.status == .pending && contentMismatch($0) == nil })
        else { return (messages.first, messages.first.flatMap(mismatch)) }
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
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
                URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.lowercased() == expectedFile.stem
            } ?? false
            let exactNameAndSize = nameMatch && (sizeMatch || expectedFile.transcodedType != nil)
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
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
        let ext = url.pathExtension.lowercased()
        let transcodedType: String? = if transcodableImageExtensions.contains(ext) {
            "img"
        } else if transcodableVideoExtensions.contains(ext) {
            "video"
        } else {
            nil
        }
        return FileExpectation(name: url.lastPathComponent.lowercased(),
                               stem: url.deletingPathExtension().lastPathComponent.lowercased(),
                               size: size, transcodedType: transcodedType)
    }
}
