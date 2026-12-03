import Foundation
import SmithCore

struct MailConfiguration: Decodable {
    struct Account: Decodable {
        let accountId: String
        let addresses: [String]?
    }

    let accounts: [String: Account]

    static func validate(_ data: Data, _: URL) throws {
        guard let config = try? JSONDecoder().decode(Self.self, from: data),
              Set(config.accounts.keys.map { $0.lowercased() }).count == config.accounts.count,
              Set(config.accounts.values.map { $0.accountId.lowercased() }).count == config.accounts.count,
              config.accounts.allSatisfy({ alias, account in
                  !alias.isEmpty && alias == alias.trimmingCharacters(in: .whitespacesAndNewlines)
                      && !account.accountId.isEmpty
                      && account.accountId.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
                      && !account.accountId.contains("/")
                      && (account.addresses ?? []).allSatisfy { $0.contains("@") }
              }) else {
            throw SmithError(code: "invalid_config", message: "mail.accounts requires unique aliases and account IDs.",
                             exitCode: .usageError)
        }
    }
}

/// Only selected aliases and their exact Mailbox URL authorities enter the SQL snapshot.
struct MailAccounts {
    let mapping: [String: String]

    init(config: SmithConfig, rule: ScopeDomainRule?, requested: [String], all: Bool, listing: Bool) throws {
        let configured = config.domainConfig(MailConfiguration.self, for: "mail")?.accounts ?? [:]
        let granted = Set(rule?.accounts?.map { $0.lowercased() } ?? [])
        let wanted = Set(requested.map { $0.lowercased() })
        if rule != nil, granted.isEmpty || !wanted.isSubset(of: granted) {
            throw SmithError.scopeDenied("This Scope Token does not grant the requested Mail Account.")
        }
        guard wanted.count <= 1, !all || wanted.isEmpty else {
            throw SmithError(code: "invalid_account_selection", message: "Choose one account or --all-accounts.",
                             exitCode: .usageError)
        }
        let available = configured.filter { rule == nil || granted.contains($0.key.lowercased()) }
        let count = rule == nil ? available.count : granted.count
        guard listing || all || !wanted.isEmpty || count <= 1 else {
            throw SmithError(code: "account_required", message: "Pass --account <alias> or --all-accounts.",
                             exitCode: .usageError)
        }
        mapping = available.filter { wanted.isEmpty || wanted.contains($0.key.lowercased()) }.mapValues(\.accountId)
        if !wanted.isEmpty && mapping.isEmpty {
            throw SmithError(code: "account_not_found", message: "Mail Account alias is not configured.",
                             exitCode: .notFound)
        }
    }
}
