import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Scope-filtered SQL candidate lookup, `vDSP_dotpr` ranking, slice deduplication, and live hydration + tombstoning.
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
        since: Int64? = nil,
        before: Int64? = nil,
        limit: Int = 25,
        scopeToken: String? = nil,
        scopeDocument: ScopeFileDocument? = nil,
        registry: DomainRegistry = .shared,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours,
        reranker: SearchReranker? = nil
    ) async throws -> SmithPage<EmptyOutcomeExtras, SearchResultItem> {
        guard limit > 0 else {
            throw SmithError(code: "invalid_limit", message: "Pass a positive --limit.", exitCode: .usageError)
        }
        if let since, let before, since > before {
            throw SmithError(
                code: "invalid_time_range", message: "--since must not be after --before.", exitCode: .usageError
            )
        }
        let slices = try SemanticIndexScope.resolve(
            requestedDomains: requestedDomains,
            defaultDomains: SearchDomainKind.allCases,
            requestedAccount: requestedAccount,
            caller: SemanticIndexCaller(scopeToken: scopeToken, scopeDocument: scopeDocument, registry: registry)
        )
        let filter = SemanticIndexScope.sqlFilter(slices)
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

        let ranked = try rankedCandidates(
            filter, space: activeSpace, since: since, before: before, queryVector: queryVector
        )
        let (results, rerankWarning) = try await topResults(ranked, query: query, limit: limit, reranker: reranker)
        let status = try SemanticIndexDatabase.inspectStatus(
            at: databaseURL, now: now, staleAfterHours: staleAfterHours, scope: slices
        )
        let warnings = [status.warning, rerankWarning].compactMap { $0 }
        return SmithPage(outcome: SmithOutcome(warnings: warnings.isEmpty ? nil : warnings), results: results)
    }

    static let defaultAccountScope = "default"

    private static let notReady = SmithError(
        code: "search_index_not_ready",
        message: "The Semantic Index holds nothing for the domains and accounts this search may read.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Run cobble search index sync.",
        retrySafe: true
    )

    private func topResults(
        _ ranked: [SemanticHydrationCandidate], query: String, limit: Int, reranker: SearchReranker?
    ) async throws -> (results: [SearchResultItem], warning: String?) {
        guard let reranker else { return (try await liveResults(ranked, limit: limit), nil) }
        let judgeLimit = SearchReranker.candidateLimit(for: limit)
        let window = try await liveResults(ranked, limit: max(limit, judgeLimit))
        let judged = Array(window.prefix(judgeLimit))
        let tail = window.count > judgeLimit ? Array(window.dropFirst(judgeLimit)) : []
        let reranked = await reranker.rerank(judged, query: query)
        return (Array((reranked.results + tail).prefix(limit)), reranked.warning)
    }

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
                    spanStart: candidate.spanStart.map(Self.isoTimestamp),
                    spanEnd: candidate.spanEnd.map(Self.isoTimestamp),
                    item: item
                ))
            case .notFound:
                try withDatabase {
                    try $0.deleteSource(
                        domain: candidate.domain, accountScope: candidate.accountScope, sourceID: candidate.sourceID
                    )
                }
            case .emptySlice:
                try withDatabase { try $0.deleteItem(candidate.itemKey) }
            case .denied, .unavailable:
                continue
            }
        }
        return results
    }

    private static func isoTimestamp(_ epochSeconds: Int64) -> String {
        SemanticIndexDatabase.timestamp(Date(timeIntervalSince1970: TimeInterval(epochSeconds)))
    }

    private func indexedVectorSpaces(_ filter: (sql: String, bindings: [SmithSQLiteValue])) throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return [] }
        if let version = try SemanticIndexDatabase.readMetaValue("schema_version", at: databaseURL),
           version != SemanticIndexDatabase.schemaVersion {
            throw SemanticIndexDatabase.schemaMismatchError(stored: version)
        }
        return try withDatabase { database in
            Set(try database.query(
                "SELECT DISTINCT v.vector_space_id FROM index_items i "
                    + "JOIN index_vectors v ON v.item_key = i.item_key WHERE \(filter.sql)",
                filter.bindings
            ) { $0.string(at: 0) }.compactMap { $0 })
        }
    }

    private func rankedCandidates(
        _ filter: (sql: String, bindings: [SmithSQLiteValue]),
        space: String,
        since: Int64?,
        before: Int64?,
        queryVector: [Float]
    ) throws -> [SemanticHydrationCandidate] {
        var sql = "SELECT i.item_key, i.domain, i.account_scope, i.source_id, i.chunk_id, "
            + "i.span_start, i.span_end, v.vec_768 FROM index_items i "
            + "JOIN index_vectors v ON v.item_key = i.item_key "
            + "WHERE \(filter.sql) AND v.vector_space_id = ?"
        var bindings = filter.bindings + [.text(space)]
        if let since {
            sql += " AND COALESCE(i.span_end, i.updated_at) >= ?"
            bindings.append(.integer(since))
        }
        if let before {
            sql += " AND COALESCE(i.span_start, i.updated_at) <= ?"
            bindings.append(.integer(before))
        }
        let rows = try withDatabase { database in
            try database.query(sql, bindings, map: Self.decodeRow).compactMap { $0 }
        }
        let scoredSlices: [SemanticHydrationCandidate] = try Dictionary(grouping: rows, by: \.item.itemKey)
            .values
            .compactMap { group -> SemanticHydrationCandidate? in
            guard let item = group.first?.item else { return nil }
            return SemanticHydrationCandidate(
                itemKey: item.itemKey, domain: item.domain, accountScope: item.accountScope,
                sourceID: item.sourceID, chunkID: item.chunkID, spanStart: item.spanStart, spanEnd: item.spanEnd,
                score: try VectorScorer.dotProduct(query: queryVector, pooling: group.map(\.blob))
            )
        }
        return Self.deduplicateAndSort(scoredSlices)
    }

    private static func decodeRow(
        _ row: SmithSQLiteRow
    ) -> (item: SemanticHydrationCandidate, blob: Data)? {
        guard let itemKey = row.string(at: 0), let domain = row.string(at: 1).flatMap(SearchDomainKind.init),
              let account = row.string(at: 2), let sourceID = row.string(at: 3),
              let blob = row.data(at: 7) else { return nil }
        let item = SemanticHydrationCandidate(
            itemKey: itemKey, domain: domain, accountScope: account, sourceID: sourceID,
            chunkID: row.string(at: 4) ?? "", spanStart: row.int64(at: 5), spanEnd: row.int64(at: 6), score: 0
        )
        return (item, blob)
    }

    /// Multi-slice whole records (Emails, Voice Memos, etc.) appear once at their strongest slice score, while
    /// distinct dated Conversation session slices remain individual candidates.
    private static func deduplicateAndSort(_ candidates: [SemanticHydrationCandidate]) -> [SemanticHydrationCandidate] {
        var bestByGroup: [String: SemanticHydrationCandidate] = [:]
        for candidate in candidates {
            let groupKey = candidate.domain == .messages
                ? candidate.itemKey
                : "\(candidate.domain.rawValue)\u{0}\(candidate.accountScope.lowercased())\u{0}\(candidate.sourceID)"
            if let existing = bestByGroup[groupKey] {
                if (candidate.score, existing.itemKey) > (existing.score, candidate.itemKey) {
                    bestByGroup[groupKey] = candidate
                }
            } else {
                bestByGroup[groupKey] = candidate
            }
        }
        return bestByGroup.values.sorted { ($1.score, $0.itemKey) < ($0.score, $1.itemKey) }
    }

    private func withDatabase<T>(_ body: (SemanticIndexDatabase) throws -> T) throws -> T {
        let database = try SemanticIndexDatabase(url: databaseURL, allowSchemaReset: false)
        database.sqlObserver = sqlObserver
        return try body(database)
    }
}
