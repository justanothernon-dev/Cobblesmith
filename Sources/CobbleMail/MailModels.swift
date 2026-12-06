import Foundation
import SmithCore

public struct MailOutcomeExtras: SmithDomainOutcomeExtras {
    public var syncedAt: Date?
    public var newestDateReceived: Date?
}

/// What `mail index` and `cobble doctor` report about the local full-body search index.
public struct MailBodyIndexStatus: Encodable, Sendable, Equatable {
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
    let addresses: [String]?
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

    private enum CodingKeys: String, CodingKey {
        case handle
        case displayName = "name"
    }
}

public struct MailEmailItem: Encodable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case account, emailId, internetMessageId, subject, summary, summaryTruncated, dateReceived
        case unread, flagged, sender, recipients
        case body, bodyDownloaded, bodyState
    }

    let rowID: Int64
    let accountID: String
    let mailboxPath: String
    let account: String
    let emailId: String
    var internetMessageId: String?
    var subject: String?
    var summary: String?
    var summaryTruncated: Bool?
    let dateReceived: Date?
    let unread: Bool?
    let flagged: Bool?
    var sender: MailParticipant?
    var recipients: [MailParticipant]?
    var body: String?
    var bodyDownloaded: Bool?
    var bodyState: MailBodyState?

    mutating func selectSummary() {
        internetMessageId = nil
        if let summary {
            let preview = SmithTextTruncation.truncate(summary, maxCharacters: 160)
            self.summary = preview.text
            summaryTruncated = preview.truncated ? true : nil
        }
    }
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
    case attachment(SmithPage<MailOutcomeExtras, MailAttachmentReceipt>)
    case accounts(SmithPage<MailOutcomeExtras, MailAccountItem>)
    case mailboxes(SmithPage<MailOutcomeExtras, MailboxItem>)
    case emails(SmithPage<MailOutcomeExtras, MailEmailItem>)
    case threads(SmithPage<MailOutcomeExtras, MailThreadItem>)

    public func render() throws -> PermissionHostOneShotResult {
        switch self {
        case let .attachment(page): return try SmithRenderer.renderList(page)
        case let .accounts(page): return try SmithRenderer.renderList(page)
        case let .mailboxes(page): return try SmithRenderer.renderList(page)
        case let .emails(page): return try SmithRenderer.renderList(page)
        case let .threads(page): return try SmithRenderer.renderList(page)
        }
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        try render()
    }
}
