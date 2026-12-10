import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// One domain the caller may search or sync, with the account scopes it is limited to (`nil` for all).
package struct SemanticIndexScopeSlice: Sendable, Equatable {
    package let domain: SearchDomainKind
    package let accounts: [String]?

    package init(domain: SearchDomainKind, accounts: [String]? = nil) {
        self.domain = domain
        self.accounts = accounts
    }
}

/// Resolves requested domains and optional account filter and renders the SQL filter every Semantic Index read binds.
package enum SemanticIndexScope {
    package static func resolve(
        requestedDomains: [SearchDomainKind]?,
        defaultDomains: [SearchDomainKind],
        requestedAccount: String?
    ) -> [SemanticIndexScopeSlice] {
        var seen: Set<SearchDomainKind> = []
        let domains = (requestedDomains ?? defaultDomains).filter { seen.insert($0).inserted }
        let requested = requestedAccount.map { [$0] }
        return domains.map { SemanticIndexScopeSlice(domain: $0, accounts: requested) }
    }

    /// `(i.domain IN (...) OR (i.domain IN (?) AND i.account_scope IN (...)))` over `index_items AS i`.
    static func sqlFilter(_ slices: [SemanticIndexScopeSlice]) -> (sql: String, bindings: [SmithSQLiteValue]) {
        var clauses: [String] = []
        var bindings: [SmithSQLiteValue] = []
        let open = slices.filter { $0.accounts == nil }
        if !open.isEmpty {
            clauses.append("i.domain IN (\(placeholders(open.count)))")
            bindings += open.map { .text($0.domain.rawValue) }
        }
        for slice in slices {
            guard let accounts = slice.accounts else { continue }
            clauses.append(
                "(i.domain IN (?) AND i.account_scope COLLATE NOCASE IN (\(placeholders(accounts.count))))"
            )
            bindings.append(.text(slice.domain.rawValue))
            bindings += accounts.map { .text($0) }
        }
        return (clauses.isEmpty ? "(0)" : "(" + clauses.joined(separator: " OR ") + ")", bindings)
    }

    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }
}
