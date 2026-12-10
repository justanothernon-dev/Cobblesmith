import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Scope-filtered streamed vector scoring, keyed exact-word (FTS5) matching fused by reciprocal rank, slice
/// deduplication, and live hydration + tombstoning.
package struct SemanticIndexQueryService: Sendable {
    package typealias QueryEmbedder = @Sendable (String) async throws -> EmbeddedTextBatch
    package typealias CandidateHydrator =
        @Sendable (SemanticHydrationCandidate) async throws -> SemanticHydrationOutcome
    package typealias SQLObserver = @Sendable (String, [SmithSQLiteValue]) -> Void

    package let databaseURL: URL
    package let embedQuery: QueryEmbedder
    package let hydrate: CandidateHydrator
    /// Loads the exact-word key read-only; `nil` ranks by meaning alone.
    package let lexicalKey: SemanticLexicalKey.Provider?
    package let sqlObserver: SQLObserver?

    package init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(), embedQuery: @escaping QueryEmbedder,
        hydrate: @escaping CandidateHydrator, lexicalKey: SemanticLexicalKey.Provider? = nil,
        sqlObserver: SQLObserver? = nil
    ) {
        self.databaseURL = databaseURL; self.embedQuery = embedQuery; self.hydrate = hydrate
        self.lexicalKey = lexicalKey; self.sqlObserver = sqlObserver
    }

    package func search(
        query: String,
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        since: Int64? = nil,
        before: Int64? = nil,
        limit: Int = 25,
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
        let slices = SemanticIndexScope.resolve(
            requestedDomains: requestedDomains, defaultDomains: SearchDomainKind.allCases,
            requestedAccount: requestedAccount
        )
        let sliceScan = try indexedVectorSpaces(SemanticIndexScope.sqlFilter(slices))
        guard !sliceScan.spaces.isEmpty else { throw Self.notReady }

        let batch = try await embedQuery(SemanticVectorSpace.formatQuery(query))
        guard let queryVector = batch.vectors.first, queryVector.count == SemanticVectorSpace.dimension else {
            throw SmithError(
                code: "search_embedding_invalid",
                message: "The embedder did not return a \(SemanticVectorSpace.dimension)-dimension query vector.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        let activeSpace = SemanticVectorSpace.id(modelRevision: batch.modelID)
        guard sliceScan.spaces.contains(activeSpace) else {
            throw SmithError(
                code: "search_index_vector_space_mismatch",
                message: "The Semantic Index holds vectors from \(sliceScan.spaces.sorted().joined(separator: ", ")), "
                    + "but the embedder now produces \(activeSpace).",
                exitCode: .usageError, remediation: "Run cobble search index rebuild."
            )
        }
        let (ranked, lexicalWarning) = try rankedCandidates(
            SemanticIndexVectorScan(
                slices: requestedDomains == nil && requestedAccount == nil ? nil : slices,
                space: activeSpace, since: since, before: before, isLegacyV3: sliceScan.isLegacyV3
            ),
            query: query, queryVector: queryVector
        )
        let (results, rerankWarning) = try await topResults(
            ranked, query: query, limit: limit, reranker: reranker, allowTombstones: !sliceScan.isLegacyV3
        )
        let status = try SemanticIndexDatabase.inspectStatus(
            at: databaseURL, now: now, staleAfterHours: staleAfterHours, scope: slices
        )
        let warnings = [status.warning, lexicalWarning, rerankWarning].compactMap { $0 }
        return SmithPage(outcome: SmithOutcome(warnings: warnings.isEmpty ? nil : warnings), results: results)
    }

    static let defaultAccountScope = "default"

    private static let notReady = SmithError(
        code: "search_index_not_ready",
        message: "The Semantic Index holds nothing for the domains and accounts this search may read.",
        exitCode: .runtimeOrUncertainFailure, remediation: "Run cobble search index sync.", retrySafe: true
    )

    private func topResults(
        _ ranked: [SemanticHydrationCandidate], query: String, limit: Int,
        reranker: SearchReranker?, allowTombstones: Bool
    ) async throws -> (results: [SearchResultItem], warning: String?) {
        guard let reranker else {
            return (try await liveResults(ranked, limit: limit, allowTombstones: allowTombstones), nil)
        }
        let judgeLimit = SearchReranker.candidateLimit(for: limit)
        let window = try await liveResults(ranked, limit: max(limit, judgeLimit), allowTombstones: allowTombstones)
        let judged = Array(window.prefix(judgeLimit))
        let tail = window.count > judgeLimit ? Array(window.dropFirst(judgeLimit)) : []
        let reranked = await reranker.rerank(judged, query: query)
        return (Array((reranked.results + tail).prefix(limit)), reranked.warning)
    }

    private func liveResults(
        _ candidates: [SemanticHydrationCandidate], limit: Int, allowTombstones: Bool
    ) async throws -> [SearchResultItem] {
        var results: [SearchResultItem] = []
        for candidate in candidates {
            guard results.count < limit else { break }
            switch try await hydrate(candidate) {
            case let .found(item):
                results.append(SearchResultItem(
                    domain: candidate.domain.rawValue,
                    account: candidate.accountScope == Self.defaultAccountScope ? nil : candidate.accountScope,
                    id: candidate.sourceID, score: candidate.score,
                    spanStart: candidate.spanStart.map(Self.isoTimestamp),
                    spanEnd: candidate.spanEnd.map(Self.isoTimestamp), item: item
                ))
            case .notFound:
                guard allowTombstones else { continue }
                try withDatabase {
                    try $0.deleteSource(
                        domain: candidate.domain, accountScope: candidate.accountScope, sourceID: candidate.sourceID
                    )
                }
            case .emptySlice:
                guard allowTombstones else { continue }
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

    private func indexedVectorSpaces(
        _ filter: (sql: String, bindings: [SmithSQLiteValue])
    ) throws -> (spaces: Set<String>, isLegacyV3: Bool) {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return ([], false) }
        var isLegacyV3 = false
        if let version = try SemanticIndexDatabase.readMetaValue("schema_version", at: databaseURL),
           version != SemanticIndexDatabase.schemaVersion {
            guard version == "3" else { throw SemanticIndexDatabase.schemaMismatchError(stored: version) }
            isLegacyV3 = true
        }
        let spaces = try SemanticIndexDatabase.translating {
            try SmithSQLiteDatabase.withSnapshot(at: databaseURL.path) { connection in
                guard try connection.tables().contains("index_vectors") else { return Set<String>() }
                return Set(try connection.query(
                    "SELECT DISTINCT v.vector_space_id FROM index_items i "
                        + "JOIN index_vectors v ON v.item_key = i.item_key WHERE \(filter.sql)",
                    bindings: filter.bindings
                ) { $0.string(at: 0) }.compactMap { $0 })
            }
        }
        return (spaces, isLegacyV3)
    }

    /// Resolves the exact-word key against the `lexical_key_check` read inside the active snapshot. A locked
    /// Keychain or replaced key degrades to meaning-only ranking instead of failing the search.
    private func resolveLexicalKey(
        storedCheck: String?, isLegacyV3: Bool
    ) -> (key: SemanticLexicalKey?, warning: String?) {
        if isLegacyV3 {
            return (nil, "Exact-word matching is off because the Semantic Index is still on schema 3; "
                + "results are ranked by meaning only. Run cobble search index sync with an unlocked Keychain.")
        }
        guard let lexicalKey else { return (nil, nil) }
        do {
            guard let key = try lexicalKey(false), let storedCheck, key.check == storedCheck else {
                return (nil, "Exact-word matching is off because the Semantic Index key does not match the Keychain. "
                    + "Run cobble search index rebuild.")
            }
            return (key, nil)
        } catch {
            return (nil, "Exact-word matching is off because the login Keychain is locked or unavailable; "
                + "results are ranked by meaning only.")
        }
    }

    /// Streams one read snapshot: reads `lexical_key_check`, collects keyed-token hits (Step A), streams each
    /// item's modality group (Step B, holding one group's blobs at a time), then fuses by reciprocal rank.
    private func rankedCandidates(
        _ scan: SemanticIndexVectorScan, query: String, queryVector: [Float]
    ) throws -> (candidates: [SemanticHydrationCandidate], warning: String?) {
        var scored: [SemanticRankedSlice] = []
        var lexicalWarning: String?
        try SemanticIndexDatabase.translating {
            try SmithSQLiteDatabase.withSnapshot(at: databaseURL.path) { connection in
                let storedCheck: String? = scan.isLegacyV3
                    ? nil
                    : (try connection.query(
                        "SELECT value FROM index_meta WHERE key = ?",
                        bindings: [.text(SemanticIndexDatabase.lexicalKeyCheckMeta)]
                    ) { $0.string(at: 0) }.first ?? nil)
                let lexical = resolveLexicalKey(storedCheck: storedCheck, isLegacyV3: scan.isLegacyV3)
                lexicalWarning = lexical.warning
                let lexicalTokens = lexical.key?.tokens(in: query) ?? []
                var lexicalHits: Set<Int64> = []
                // `MATCH ''` is an SQLite error, so a query without words skips Step A.
                if !lexicalTokens.isEmpty {
                    let sql = "SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH ?"
                    let bindings: [SmithSQLiteValue] = [.text(lexicalTokens.joined(separator: " "))]
                    sqlObserver?(sql, bindings)
                    try connection.forEachRow(sql, bindings: bindings) { row in
                        if let rowID = row.int64(at: 0) { lexicalHits.insert(rowID) }
                    }
                }
                for statement in scan.statements() {
                    sqlObserver?(statement.sql, statement.bindings)
                    var group = SemanticModalityGroup(queryVector: queryVector, lexicalHits: lexicalHits)
                    try connection.forEachRow(statement.sql, bindings: statement.bindings) { row in
                        if let finished = try group.consume(row) { scored.append(finished) }
                    }
                    if let finished = try group.finish() { scored.append(finished) }
                }
            }
        }
        return (SemanticRankFusion.fuse(scored), lexicalWarning)
    }

    private func withDatabase<T>(_ body: (SemanticIndexDatabase) throws -> T) throws -> T {
        try body(try SemanticIndexDatabase(url: databaseURL, allowSchemaReset: false))
    }
}

/// Step B of a search: the vector rows one read snapshot streams. A scoped search runs one statement per
/// requested domain (and account) ordered by `idx_index_items_domain_account`; an unscoped search walks
/// `index_items` in `id` order. Both orders keep every item's modality rows contiguous without a temp sort.
struct SemanticIndexVectorScan {
    struct Statement {
        let sql: String
        let bindings: [SmithSQLiteValue]
    }

    /// `nil` searches every domain and account.
    let slices: [SemanticIndexScopeSlice]?
    let space: String
    let since: Int64?
    let before: Int64?
    var isLegacyV3: Bool = false

    private var idColumn: String { isLegacyV3 ? "i.rowid" : "i.id" }

    func statements() -> [Statement] {
        guard let slices else { return [statement(scope: nil, bindings: [], order: idColumn)] }
        let scopedOrder = "i.domain, i.account_scope, \(idColumn)"
        return slices.flatMap { slice -> [Statement] in
            let domain = SmithSQLiteValue.text(slice.domain.rawValue)
            guard let accounts = slice.accounts else {
                return [statement(scope: "i.domain = ?", bindings: [domain], order: scopedOrder)]
            }
            var seen: Set<String> = []
            return accounts.filter { seen.insert($0.lowercased()).inserted }.map { account in
                statement(
                    scope: "i.domain = ? AND i.account_scope = ? COLLATE NOCASE",
                    bindings: [domain, .text(account)], order: scopedOrder
                )
            }
        }
    }

    private func statement(scope: String?, bindings: [SmithSQLiteValue], order: String) -> Statement {
        var predicates = (scope.map { [$0] } ?? []) + ["v.vector_space_id = ?"]
        var values = bindings + [.text(space)]
        if let since {
            predicates.append("COALESCE(i.span_end, i.updated_at) >= ?")
            values.append(.integer(since))
        }
        if let before {
            predicates.append("COALESCE(i.span_start, i.updated_at) <= ?")
            values.append(.integer(before))
        }
        let select = "SELECT \(idColumn), i.item_key, i.domain, i.account_scope, i.source_id, i.chunk_id, "
            + "i.span_start, i.span_end, i.updated_at, v.modality, v.vec_768 "
            + "FROM index_items i CROSS JOIN index_vectors v ON v.item_key = i.item_key"
        let sql = "\(select) WHERE \(predicates.joined(separator: " AND ")) ORDER BY \(order)"
        return Statement(sql: sql, bindings: values)
    }
}

/// One scored slice before fusion: its cosine `score` and whether every query word matched its tokens.
struct SemanticRankedSlice {
    let candidate: SemanticHydrationCandidate
    let lexicalMatch: Bool
}

/// The modality rows (`text`, `media`) of the item being streamed; only this one item's blobs stay in memory.
struct SemanticModalityGroup {
    let queryVector: [Float]
    let lexicalHits: Set<Int64>
    private var id: Int64?
    private var candidate: SemanticHydrationCandidate?
    private var blobs: [Data] = []

    init(queryVector: [Float], lexicalHits: Set<Int64>) {
        self.queryVector = queryVector
        self.lexicalHits = lexicalHits
    }

    /// Adds one row, returning the previous item once a new item's rows begin.
    mutating func consume(_ row: SmithSQLiteRow) throws -> SemanticRankedSlice? {
        guard let rowID = row.int64(at: 0) else { return nil }
        var finished: SemanticRankedSlice?
        if rowID != id {
            finished = try finish()
            id = rowID
            candidate = Self.decode(row)
        }
        if let blob = row.data(at: 10) { blobs.append(blob) }
        return finished
    }

    /// Scores the held item with the pooled normalized cosine and releases its blobs.
    mutating func finish() throws -> SemanticRankedSlice? {
        defer { id = nil; candidate = nil; blobs = [] }
        guard let id, let item = candidate, !blobs.isEmpty else { return nil }
        let score = try VectorScorer.dotProduct(query: queryVector, pooling: blobs)
        return SemanticRankedSlice(
            candidate: SemanticHydrationCandidate(
                itemKey: item.itemKey, domain: item.domain, accountScope: item.accountScope,
                sourceID: item.sourceID, chunkID: item.chunkID, spanStart: item.spanStart,
                spanEnd: item.spanEnd, score: score
            ),
            lexicalMatch: lexicalHits.contains(id)
        )
    }

    private static func decode(_ row: SmithSQLiteRow) -> SemanticHydrationCandidate? {
        guard let itemKey = row.string(at: 1), let domain = row.string(at: 2).flatMap(SearchDomainKind.init),
              let account = row.string(at: 3), let sourceID = row.string(at: 4) else { return nil }
        return SemanticHydrationCandidate(
            itemKey: itemKey, domain: domain, accountScope: account, sourceID: sourceID,
            chunkID: row.string(at: 5) ?? "", spanStart: row.int64(at: 6), spanEnd: row.int64(at: 7), score: 0
        )
    }
}

/// Reciprocal-rank fusion (`k = 60`) of the meaning rank with the exact-word rank. A slice without an exact-word
/// match adds nothing, so a query no item matches by words keeps its meaning-only order. `score` stays cosine.
enum SemanticRankFusion {
    static let constant = 60.0

    private struct Fused {
        let candidate: SemanticHydrationCandidate; let denseRank: Int; let fusedScore: Double
    }

    static func fuse(_ slices: [SemanticRankedSlice]) -> [SemanticHydrationCandidate] {
        let dense = slices.sorted {
            ($1.candidate.score, $0.candidate.itemKey) < ($0.candidate.score, $1.candidate.itemKey)
        }
        guard dense.contains(where: \.lexicalMatch) else {
            var seen: Set<String> = []
            return dense.compactMap { slice in
                seen.insert(groupKey(for: slice.candidate)).inserted ? slice.candidate : nil
            }
        }
        var lexicalRank = 0
        var bestByGroup: [String: Fused] = [:]
        for (index, slice) in dense.enumerated() {
            var value = 1 / (constant + Double(index + 1))
            if slice.lexicalMatch {
                lexicalRank += 1
                value += 1 / (constant + Double(lexicalRank))
            }
            let entry = Fused(candidate: slice.candidate, denseRank: index, fusedScore: value)
            let key = groupKey(for: entry.candidate)
            if let existing = bestByGroup[key], !precedes(entry, existing) { continue }
            bestByGroup[key] = entry
        }
        return bestByGroup.values.sorted(by: precedes).map(\.candidate)
    }

    private static func groupKey(for candidate: SemanticHydrationCandidate) -> String {
        // Multi-slice whole records (Emails, Voice Memos, etc.) appear once at their best-fused slice, while
        // distinct dated Conversation session slices remain individual candidates.
        candidate.domain == .messages
            ? candidate.itemKey
            : "\(candidate.domain.rawValue)\u{0}\(candidate.accountScope.lowercased())\u{0}\(candidate.sourceID)"
    }

    private static func precedes(_ lhs: Fused, _ rhs: Fused) -> Bool {
        lhs.fusedScore != rhs.fusedScore ? lhs.fusedScore > rhs.fusedScore : lhs.denseRank < rhs.denseRank
    }
}
