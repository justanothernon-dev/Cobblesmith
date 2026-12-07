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
        guard limit > 0 else {
            throw SmithError(code: "invalid_limit", message: "Pass a positive --limit.", exitCode: .usageError)
        }
        let slices = try SemanticIndexScope.resolve(
            requestedDomains: requestedDomains,
            defaultDomains: SearchDomainKind.allCases,
            requestedAccount: requestedAccount,
            caller: SemanticIndexCaller(scopeToken: scopeToken, scopeDocument: scopeDocument, registry: registry)
        )
        let filter = SemanticIndexScope.sqlFilter(slices)

        // Nothing indexed for this scope is settled before the query ever reaches the embedder.
        let spaces = try indexedVectorSpaces(filter)
        guard !spaces.isEmpty else { throw Self.notReady }

        let batch = try await embedQuery(SemanticVectorSpace.formatQuery(query))
        guard let queryVector = batch.vectors.first, queryVector.count == SemanticVectorSpace.dimension else {
            throw SmithError(
                code: "search_embedding_invalid",
                message: "The embedder did not return a \(SemanticVectorSpace.dimension)-dimension query vector.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        let activeSpace = SemanticVectorSpace.id(modelRevision: batch.modelID)
        guard spaces.contains(activeSpace) else {
            throw SmithError(
                code: "search_index_vector_space_mismatch",
                message: "The Semantic Index holds vectors from \(spaces.sorted().joined(separator: ", ")), "
                    + "but the embedder now produces \(activeSpace).",
                exitCode: .usageError,
                remediation: "Run cobble search index rebuild."
            )
        }

        let results = try await liveResults(
            rankedCandidates(filter, space: activeSpace, queryVector: queryVector), limit: limit
        )
        let status = try SemanticIndexDatabase.inspectStatus(
            at: databaseURL, now: now, staleAfterHours: staleAfterHours, scope: slices
        )
        return SmithPage(outcome: SmithOutcome(warnings: status.warning.map { [$0] }), results: results)
    }

    /// Reads candidates live, best first, until `limit` of them are still there and readable.
    private func liveResults(
        _ candidates: [SemanticHydrationCandidate], limit: Int
    ) async throws -> [SearchResultItem] {
        var results: [SearchResultItem] = []
        for candidate in candidates {
            guard results.count < limit else { break }
            switch try await hydrate(candidate) {
            case let .found(item):
                results.append(SearchResultItem(
                    domain: candidate.domain.rawValue,
                    account: candidate.accountScope == Self.defaultAccountScope ? nil : candidate.accountScope,
                    id: candidate.sourceID,
                    score: candidate.score,
                    item: item
                ))
            case .notFound:
                // The source record is gone from its Apple store, so its vector goes too.
                try withDatabase { try $0.deleteItem(candidate.itemKey) }
            case .denied:
                continue
            }
        }
        return results
    }

    /// The `account_scope` of a domain that has no accounts.
    static let defaultAccountScope = "default"

    private static let notReady = SmithError(
        code: "search_index_not_ready",
        message: "The Semantic Index holds nothing for the domains and accounts this search may read.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Run cobble search index sync.",
        retrySafe: true
    )

    /// Every `vector_space_id` that has a vector inside the allowed scope. A missing index file is not
    /// created just to find it empty.
    private func indexedVectorSpaces(_ filter: (sql: String, bindings: [SmithSQLiteValue])) throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [] }
        return try withDatabase { database in
            Set(try database.query(
                "SELECT DISTINCT v.vector_space_id FROM index_items i "
                    + "JOIN index_vectors v ON v.item_key = i.item_key WHERE \(filter.sql)",
                filter.bindings
            ) { $0.string(at: 0) }.compactMap { $0 })
        }
    }

    /// Scores every allowed item of the active space in one pass, best first. An item with both a text and a
    /// media vector is scored by their normalized mean.
    private func rankedCandidates(
        _ filter: (sql: String, bindings: [SmithSQLiteValue]), space: String, queryVector: [Float]
    ) throws -> [SemanticHydrationCandidate] {
        let rows = try withDatabase { database in
            try database.query(
                "SELECT i.item_key, i.domain, i.account_scope, i.source_id, v.vec_768 FROM index_items i "
                    + "JOIN index_vectors v ON v.item_key = i.item_key "
                    + "WHERE \(filter.sql) AND v.vector_space_id = ?",
                filter.bindings + [.text(space)]
            ) { row -> (item: SemanticHydrationCandidate, blob: Data)? in
                guard let itemKey = row.string(at: 0), let domain = row.string(at: 1).flatMap(SearchDomainKind.init),
                      let account = row.string(at: 2), let sourceID = row.string(at: 3),
                      let blob = row.data(at: 4) else { return nil }
                let item = SemanticHydrationCandidate(
                    itemKey: itemKey, domain: domain, accountScope: account, sourceID: sourceID, score: 0
                )
                return (item, blob)
            }
            .compactMap { $0 }
        }
        return try Dictionary(grouping: rows, by: \.item.itemKey).values.compactMap { group in
            guard let item = group.first?.item else { return nil }
            return SemanticHydrationCandidate(
                itemKey: item.itemKey, domain: item.domain, accountScope: item.accountScope, sourceID: item.sourceID,
                score: try VectorScorer.dotProduct(query: queryVector, pooling: group.map(\.blob))
            )
        }
        .sorted { ($1.score, $0.itemKey) < ($0.score, $1.itemKey) }
    }

    private func withDatabase<T>(_ body: (SemanticIndexDatabase) throws -> T) throws -> T {
        let database = try SemanticIndexDatabase(url: databaseURL)
        database.sqlObserver = sqlObserver
        return try body(database)
    }
}
