import Foundation
import SmithCore
import SmithIdentity

public enum MailOperation: Equatable, Sendable {
    case accounts, mailboxes(path: String?), search(String), threads, drafts

    var command: String {
        switch self {
        case .accounts: "mail accounts"
        case let .mailboxes(path): path == nil ? "mail mailboxes" : "mail mailboxes get"
        case .search: "mail search"
        case .threads: "mail threads"
        case .drafts: "mail drafts list"
        }
    }
}

public struct MailReader {
    let config: SmithConfig
    let rule: ScopeDomainRule?
    let contacts: MailContacts

    public init(config: SmithConfig, rule: ScopeDomainRule?, resolver: ContactResolver) {
        self.config = config
        self.rule = rule
        contacts = MailContacts(resolver: resolver)
    }

    public func read(_ operation: MailOperation, account: String?, allAccounts: Bool) throws -> MailReadResult {
        let query: MailSearchQuery
        if case let .search(text) = operation { query = try MailSearchQuery(text) } else { query = MailSearchQuery() }
        let requested = [account].compactMap { $0 } + query.accounts
        let accounts = try MailAccounts(config: config, rule: rule, requested: requested,
                                       all: allAccounts, listing: operation == .accounts)
        let predicate = try MailPredicate(query.filters, contacts: contacts,
                                          drafts: operation == .drafts)
        let index = try MailIndex.locate()
        let result = try index.read { database -> MailReadResult in
            let reader = try MailQueries(database: database, accounts: accounts)
            let freshness = index.freshness(newest: try reader.newest())
            let meta = MailResponseMeta(command: operation.command, indexFreshness: freshness)
            switch operation {
            case .accounts: return .accounts(meta, try reader.accountItems())
            case let .mailboxes(path): return .mailboxes(meta, try reader.mailboxes(path: path))
            case .threads: return .threads(meta, try reader.threads())
            case .drafts, .search: return .emails(meta, try reader.emails(predicate, version: index.version))
            }
        }
        guard case let .emails(meta, emails) = result else { return result }
        return .emails(meta, try resolveParticipants(in: emails))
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
