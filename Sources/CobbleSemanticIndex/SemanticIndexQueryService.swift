import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Scope-filtered SQL candidate lookup, `vDSP_dotpr` ranking, and live Permission Host hydration + tombstoning.
package struct SemanticIndexQueryService: Sendable {
    package typealias QueryEmbedder = @Sendable (String) async throws -> EmbeddedTextBatch
    package typealias CandidateHydrator =
        @Sendable (SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome
    package typealias SQLObserver = @Sendable (String, [SmithSQLiteValue]) -> Void

    package let databaseURL: URL
    package let embedQuery: QueryEmbedder
    package let hydrate: CandidateHydrator
    package let sqlObserver: SQLObserver?

    package init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        embedQuery: @escaping QueryEmbedder,
        hydrate: @escaping CandidateHydrator,
        sqlObserver: SQLObserver? = nil
    ) {
        self.databaseURL = databaseURL
        self.embedQuery = embedQuery
        self.hydrate = hydrate
        self.sqlObserver = sqlObserver
    }

    package func search(
        query: String,
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        limit: Int = 25,
        scopeToken: String? = nil,
        scopeDocument: ScopeFileDocument? = nil,
        registry: DomainRegistry = .shared,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) async throws -> SmithPage<EmptyOutcomeExtras, SearchResultItem> {
        _ = (
            query, requestedDomains, requestedAccount, limit, scopeToken,
            scopeDocument, registry, now, staleAfterHours
        )
        throw SmithError(code: "not_implemented", message: "SemanticIndexQueryService.search pending Slice 5")
    }
}
