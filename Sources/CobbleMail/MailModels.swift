import Foundation
import SmithCore

public struct MailResponseMeta: Encodable, Sendable {
    let command: String
    let version = SmithCore.version
    let commit = SmithCore.buildCommit
    let indexFreshness: MailIndexFreshness
}

public struct MailAccountItem: Encodable, Sendable {
    let account: String
    let accountId: String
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
    public static let preservedFalseKeys: Set<String> = ["read", "flagged"]
    let account: String
    let emailId: String
    let internetMessageId: String?
    let subject: String?
    let summary: String?
    let dateReceived: Date?
    let read: Bool
    let flagged: Bool
    var sender: MailParticipant?
    var recipients: [MailParticipant]
}

public struct MailThreadItem: Encodable, Sendable {
    let account: String
    let threadId: String
    let emailCount: Int
    let newestDateReceived: Date?
}

public enum MailReadResult: Sendable {
    case accounts(MailResponseMeta, [MailAccountItem])
    case mailboxes(MailResponseMeta, [MailboxItem])
    case emails(MailResponseMeta, [MailEmailItem])
    case threads(MailResponseMeta, [MailThreadItem])
}
