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

/// Who is asking: the caller's Scope Token (`nil` for the owner), the scopes it is checked against
/// (`nil` reads `scopes.json`), and the registered domains.
package struct SemanticIndexCaller: Sendable {
    package let scopeToken: String?
    package let scopeDocument: ScopeFileDocument?
    package let registry: DomainRegistry

    package init(
        scopeToken: String?, scopeDocument: ScopeFileDocument? = nil, registry: DomainRegistry = .shared
    ) {
        self.scopeToken = scopeToken
        self.scopeDocument = scopeDocument
        self.registry = registry
    }
}

/// Intersects the requested domains and account with the caller's Scope Token, and renders the result as the
/// SQL filter every Semantic Index read binds, so rows outside the grant are never scanned.
package enum SemanticIndexScope {
    /// A domain the caller named in `requestedDomains` is refused when ungranted, while an ungranted one of
    /// `defaultDomains` is left out. Refuses when nothing remains.
    package static func resolve(
        requestedDomains: [SearchDomainKind]?,
        defaultDomains: [SearchDomainKind],
        requestedAccount: String?,
        caller: SemanticIndexCaller
    ) throws -> [SemanticIndexScopeSlice] {
        let explicitDomains = requestedDomains != nil
        var seen: Set<SearchDomainKind> = []
        let domains = (requestedDomains ?? defaultDomains).filter { seen.insert($0).inserted }
        let requested = requestedAccount.map { [$0] }
        guard let scopeToken = caller.scopeToken else {
            return domains.map { SemanticIndexScopeSlice(domain: $0, accounts: requested) }
        }
        let document = try caller.scopeDocument ?? ScopeStore().load()
        let registry = caller.registry
        func rule(_ domain: SearchDomainKind, account: String?) throws -> ScopeDomainRule {
            try ScopePolicyEvaluator.authorize(
                token: scopeToken,
                document: document,
                request: ScopeAccessRequest(
                    domainId: domain.rawValue, requiredLevel: "r", requestedAccount: account,
                    allowAccountScopedEnumeration: true
                ),
                registry: registry
            )
        }
        var slices: [SemanticIndexScopeSlice] = []
        for domain in domains {
            let granted: ScopeDomainRule
            do {
                granted = try rule(domain, account: nil)
            } catch let error as SmithError where error.code == "scope_denied" && !explicitDomains {
                continue
            }
            // An account the caller named itself must be one the rule lists.
            if requestedAccount != nil { _ = try rule(domain, account: requestedAccount) }
            let listed = granted.accounts.flatMap { $0.isEmpty ? nil : $0 }
            slices.append(SemanticIndexScopeSlice(domain: domain, accounts: requested ?? listed))
        }
        guard !slices.isEmpty else {
            throw SmithError.scopeDenied("This Scope Token grants none of the requested search domains.")
        }
        return slices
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
