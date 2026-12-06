import Foundation
import SmithCore

/// Structured Write Receipt item emitted in `results[]` for Messages write commands.
public struct WriteReceiptItem: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["markedRead", "retrySafe", "created", "wasRunning"]
    public let conversationId: String?
    public let status: String
    public let retrySafe: Bool?
    public let sentMessageId: String?
    public let targetMessageId: String?
    public let threadRootId: String?
    public let created: Bool?
    public let markedRead: Bool?
    public let warning: String?
    public let hint: String?
    public let nextCommand: String?
    public let itemKind: String?
    public let error: ConversationInlineError?
    public let candidates: [SmithCandidate]?

    public init(
        conversationId: String? = nil,
        status: String,
        retrySafe: Bool? = nil,
        sentMessageId: String? = nil,
        targetMessageId: String? = nil,
        threadRootId: String? = nil,
        created: Bool? = nil,
        markedRead: Bool? = nil,
        warning: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil,
        itemKind: String? = nil,
        error: ConversationInlineError? = nil,
        candidates: [SmithCandidate]? = nil
    ) {
        self.conversationId = conversationId
        self.status = status
        self.retrySafe = retrySafe
        self.sentMessageId = sentMessageId
        self.targetMessageId = targetMessageId
        self.threadRootId = threadRootId
        self.created = created
        self.markedRead = markedRead
        self.warning = warning
        self.hint = Self.parkedWindowHint(hint) ?? Self.parkedWindowHint(error?.message) ?? hint
        self.nextCommand = nextCommand
        self.itemKind = itemKind
        self.error = error
        self.candidates = candidates
    }

    private static func parkedWindowHint(_ detail: String?) -> String? {
        guard detail?.localizedCaseInsensitiveContains("Timed out verifying parked Messages AX main window") == true
        else { return nil }
        return "Messages could not park its window. Leave full-screen Spaces, run cobble stop-host " +
            "--restart-messages, or use --primary-instance."
    }
}

/// Options controlling `cobble messages send`.
public struct MessagesSendOptions: Sendable, Equatable {
    public let target: String
    public let texts: [String]
    public let filePath: String?
    public let dryRun: Bool?
    public let markRead: Bool?
    public let expectLatest: String?
    public let primaryInstance: Bool

    public init(
        target: String,
        texts: [String] = [],
        filePath: String? = nil,
        dryRun: Bool? = nil,
        markRead: Bool? = nil,
        expectLatest: String? = nil,
        primaryInstance: Bool = false
    ) {
        self.target = target
        self.texts = texts
        self.filePath = filePath
        self.dryRun = dryRun
        self.markRead = markRead
        self.expectLatest = expectLatest
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling `cobble messages new`.
public struct MessagesNewOptions: Sendable, Equatable {
    public let recipients: [String]
    public let text: String
    public let title: String?
    public let name: String?
    public let dryRun: Bool?
    public let markRead: Bool?
    public let primaryInstance: Bool

    public init(
        recipients: [String],
        text: String,
        title: String? = nil,
        name: String? = nil,
        dryRun: Bool? = nil,
        markRead: Bool? = nil,
        primaryInstance: Bool = false
    ) {
        self.recipients = recipients
        self.text = text
        self.title = title
        self.name = name
        self.dryRun = dryRun
        self.markRead = markRead
        self.primaryInstance = primaryInstance
    }
}

/// Output returned by Messages write commands carrying envelope metadata, receipts, and exit code.
public struct MessagesWriteOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable, SmithRenderablePage {
    public let meta: SmithMeta
    public let results: [Item]
    public let exitCode: SmithExitCode

    public init(
        meta: SmithMeta,
        results: [Item],
        exitCode: SmithExitCode = .success
    ) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithResponseEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
    }
}
