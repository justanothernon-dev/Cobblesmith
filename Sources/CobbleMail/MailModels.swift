import Foundation
import SmithCore

public struct MailResponseMeta: Encodable, Sendable {
    let command: String
    let version = SmithCore.version
    let commit = SmithCore.buildCommit
    /// Absent only for `mail index status`, which never opens Mail's own store.
    let indexFreshness: MailIndexFreshness?
}

/// What `mail index` and `cobble doctor` report about the local full-body search index.
public struct MailBodyIndexStatus: Encodable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["present"]
    static let absent = Self(present: false, storeVersion: nil, watermarkRowId: nil, pendingCount: nil)

    let present: Bool
    let storeVersion: String?
    /// The highest Email row ID any Mail Account's sync has reached.
    let watermarkRowId: Int64?
    /// Emails waiting for Mail to download their body.
    let pendingCount: Int?
}

public struct MailAccountItem: Encodable, Sendable {
    let account: String
    let accountId: String
    let addresses: [String]
}

public struct MailboxItem: Encodable, Sendable {
    let account: String
    let path: String
    let kind: String
    let totalCount: Int
    let unreadCount: Int
}

public struct MailParticipant: Codable, Sendable {
    let handle: String
    var displayName: String?
}

public struct MailEmailItem: Encodable, Sendable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["read", "flagged", "bodyDownloaded"]
    private enum CodingKeys: String, CodingKey {
        case account, emailId, internetMessageId, subject, summary, dateReceived, read, flagged, sender, recipients
        case body, bodyDownloaded, bodyState
    }

    let rowID: Int64
    let accountID: String
    let mailboxPath: String
    let account: String
    let emailId: String
    let internetMessageId: String?
    var subject: String?
    let summary: String?
    let dateReceived: Date?
    let read: Bool
    let flagged: Bool
    var sender: MailParticipant?
    var recipients: [MailParticipant]
    var body: String?
    var bodyDownloaded: Bool?
    var bodyState: MailBodyState?
}

enum MailBodyState: String, Encodable, Sendable {
    case complete, partialAttachments, bodyNotDownloaded
}

struct MailIndexedAttachment {
    let part: String
    let name: String
}

public struct MailAttachmentReceipt: Encodable, Sendable {
    let account: String
    let emailId: String
    let name: String?
    let part: String
    let path: String
    let bytesWritten: Int
}

public struct MailThreadItem: Encodable, Sendable {
    let account: String
    let threadId: String
    let emailCount: Int
    let newestDateReceived: Date?
}

public enum MailReadResult: Sendable, SmithRenderablePage {
    case attachment(MailResponseMeta, [MailAttachmentReceipt])
    case accounts(MailResponseMeta, [MailAccountItem])
    case mailboxes(MailResponseMeta, [MailboxItem])
    case emails(MailResponseMeta, [MailEmailItem])
    case threads(MailResponseMeta, [MailThreadItem])

    public func render() throws -> PermissionHostOneShotResult {
        switch self {
        case let .attachment(meta, items):
            return try Self.legacyEnvelope(meta: meta, results: items)
        case let .accounts(meta, items):
            return try Self.legacyEnvelope(meta: meta, results: items)
        case let .mailboxes(meta, items):
            return try Self.legacyEnvelope(meta: meta, results: items)
        case let .emails(meta, items):
            return try Self.legacyEnvelope(meta: meta, results: items)
        case let .threads(meta, items):
            return try Self.legacyEnvelope(meta: meta, results: items)
        }
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        try render()
    }

    private static func legacyEnvelope<Item: Encodable & Sendable>(
        meta: MailResponseMeta, results: [Item]
    ) throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: 0, stdout: Data((json + "\n").utf8))
    }
}
