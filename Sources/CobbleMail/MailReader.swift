import Foundation
import SmithCore
import SmithIdentity

public enum MailOperation: Equatable, Sendable {
    case accounts, mailboxes(path: String?), search(String), threads, drafts

    case get(String, wrap: Bool), read(String, limit: Int, wrap: Bool), thread(String, wrap: Bool)
    case draft(String, wrap: Bool), saveAttachment(MailAttachmentRequest)

    public var queryAccount: String? {
        searchText.flatMap { (try? MailSearchQuery($0))?.accounts.first }
    }

    var command: String {
        switch self {
        case .accounts: "mail accounts"
        case let .mailboxes(path): path == nil ? "mail mailboxes" : "mail mailboxes get"
        case .search: "mail search"
        case .threads: "mail threads"
        case .drafts: "mail drafts list"
        case .get: "mail get"
        case .read: "mail read"
        case .thread: "mail thread"
        case .draft: "mail drafts get"
        case .saveAttachment: "mail attachments save"
        }
    }
}

public struct MailReader {
    let config: SmithConfig
    let rule: ScopeDomainRule?
    let contacts: MailContacts
    var bodyIndex = MailBodyIndex.live()
    var locate: () throws -> MailIndex = MailIndex.locate

    public init(config: SmithConfig, rule: ScopeDomainRule?, resolver: ContactResolver) {
        self.config = config
        self.rule = rule
        contacts = MailContacts(resolver: resolver)
    }

    public func read(_ operation: MailOperation, account: String?, allAccounts: Bool) throws -> MailReadResult {
        let query = try operation.searchText.map { try MailSearchQuery($0) } ?? MailSearchQuery()
        let requested = [account].compactMap { $0 } + query.accounts
        let (accounts, index) = try MailAccounts.resolve(
            config: config, rule: rule,
            selection: .init(requested: requested, all: allAccounts, listing: operation == .accounts),
            locate: locate
        )
        var predicate = try MailPredicate(query.filters, contacts: contacts, drafts: operation.requiresDraft)
        let limit = try operation.applyTarget(to: &predicate, version: index.version)
        try constrainBody(&predicate, to: query.terms, in: index, accounts: accounts)
        let (result, attachments) = try index.read { database -> (MailReadResult, [MailIndexedAttachment]) in
            let reader = try MailQueries(database: database, accounts: accounts)
            let meta = MailResponseMeta(command: operation.command, indexFreshness: index.freshness(
                newest: try reader.newest()
            ))
            switch operation {
            case .accounts: return (.accounts(meta, try reader.accountItems()), [])
            case let .mailboxes(path): return (.mailboxes(meta, try reader.mailboxes(path: path)), [])
            case .threads: return (.threads(meta, try reader.threads()), [])
            default:
                let emails = try reader.emails(predicate, version: index.version,
                                               ascending: operation.oldestFirst, limit: limit)
                if case .saveAttachment = operation, emails.count == 1, let email = emails.first {
                    return (.emails(meta, emails), try reader.attachments(for: email.rowID))
                }
                return (.emails(meta, emails), [])
            }
        }
        guard case let .emails(meta, emails) = result else { return result }
        if operation.requiresSingleEmail { try Self.requireSingleEmail(emails) }
        let files = MailLocalFiles(versionURL: index.url.deletingLastPathComponent().deletingLastPathComponent())
        switch operation {
        case .get, .read, .thread, .draft:
            let withBodies = try emails.map { try Self.withBody($0, operation: operation, files: files) }
            return .emails(meta, try resolveParticipants(in: withBodies))
        case let .saveAttachment(request):
            let receipt = try files.export(request, email: emails[0], indexed: attachments)
            return .attachment(meta, [receipt])
        default:
            return .emails(meta, try resolveParticipants(in: emails))
        }
    }

    /// Body matches are only candidates: the Envelope Index query still joins them to the caller's
    /// permitted Mailboxes, so a match in another Mail Account never leaves SQLite.
    private func constrainBody(
        _ predicate: inout MailPredicate, to terms: [MailBodyTerm], in index: MailIndex, accounts: MailAccounts
    ) throws {
        guard !terms.isEmpty else { return }
        let rowIDs = try bodyIndex.candidates(terms, storeVersion: index.version,
                                              accountIDs: Array(accounts.mapping.values))
        predicate.constrain("m.rowid IN (SELECT value FROM json_each(CAST(? AS TEXT)))",
                            .blob(try JSONEncoder().encode(rowIDs)))
    }

    private static func requireSingleEmail(_ emails: [MailEmailItem]) throws {
        if emails.isEmpty {
            throw SmithError(code: "email_not_found", message: "No Email matches in the selected Mail Accounts.",
                             exitCode: .notFound)
        }
        guard emails.count == 1 else {
            throw SmithError(code: "ambiguous_email", message: "Multiple Emails match. Use a store-qualified Email ID.",
                             exitCode: .usageError)
        }
    }

    private static func withBody(
        _ email: MailEmailItem, operation: MailOperation, files: MailLocalFiles
    ) throws -> MailEmailItem {
        let message = try files.message(email, at: files.buckets(for: email))
        let body = MailBody(content: message?.content, partial: message?.partial == true)
        if operation.requiresSingleEmail, message == nil { throw MailLocalError.bodyMissing }
        var updated = email
        updated.subject = message?.content.subject ?? updated.subject.map(MailMIMEText.header)
        updated.body = operation.wrapsBody ? body.text.map(MailBody.fenced) : body.text
        updated.bodyState = body.state
        updated.bodyDownloaded = body.downloaded
        return updated
    }

    private func resolveParticipants(in emails: [MailEmailItem]) throws -> [MailEmailItem] {
        let handles = Set(emails.flatMap { [$0.sender?.handle].compactMap { $0 } + $0.recipients.map(\.handle) })
        let names = try contacts.displayNames(handles)
        func resolved(_ person: MailParticipant) -> MailParticipant {
            MailParticipant(handle: person.handle, displayName: names[person.handle] ?? person.displayName)
        }
        return emails.map {
            var email = $0
            email.sender = email.sender.map(resolved)
            email.recipients = email.recipients.map(resolved)
            return email
        }
    }
}
