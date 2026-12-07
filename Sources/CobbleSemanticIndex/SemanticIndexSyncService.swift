import CryptoKit
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Incremental and full-rebuild ingestion into `SemanticIndexDatabase`, calling an embedder only for vectors.
public struct SemanticIndexSyncService: Sendable {
    public typealias SourceFetcher = @Sendable (SearchDomainKind, String?) async throws -> [SemanticSourceDocument]
    public typealias BatchEmbedder = @Sendable ([String]) async throws -> EmbeddedTextBatch

    /// The most texts one embedder call carries.
    static let embeddingBatchSize = 32

    public let databaseURL: URL
    public let fetchDocuments: SourceFetcher
    public let embedTexts: BatchEmbedder

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        fetchDocuments: @escaping SourceFetcher,
        embedTexts: @escaping BatchEmbedder
    ) {
        self.databaseURL = databaseURL
        self.fetchDocuments = fetchDocuments
        self.embedTexts = embedTexts
    }

    public func sync(
        requestedDomains: [SearchDomainKind]? = nil,
        requestedAccount: String? = nil,
        scopeToken: String? = nil,
        scopeDocument: ScopeFileDocument? = nil,
        registry: DomainRegistry = .shared,
        rebuildFirst: Bool = false,
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) async throws -> SearchIndexStatus {
        let slices = try SemanticIndexScope.resolve(
            requestedDomains: requestedDomains,
            defaultDomains: SearchDomainKind.defaultSyncDomains,
            requestedAccount: requestedAccount,
            caller: SemanticIndexCaller(scopeToken: scopeToken, scopeDocument: scopeDocument, registry: registry)
        )
        if rebuildFirst {
            try withDatabase { database in
                if requestedDomains == nil, requestedAccount == nil, scopeToken == nil {
                    try database.rebuild()
                } else {
                    let filter = SemanticIndexScope.sqlFilter(slices)
                    try database.run("DELETE FROM index_items AS i WHERE \(filter.sql)", filter.bindings)
                }
            }
        }
        let stamp = SemanticIndexDatabase.timestamp(now)
        for slice in slices {
            for account in slice.accounts.map({ $0.map(Optional.some) }) ?? [nil] {
                let fetched = try await fetchDocuments(slice.domain, account)
                let part = SyncPart(domain: slice.domain, account: account, documents: fetched)
                try await embedChanged(in: part)
                // The slice's watermark moves only once its last transaction has committed.
                // Messages fetches a bounded recent window, so older Conversations stay indexed and tombstone live.
                try withDatabase { database in
                    if slice.domain != .messages {
                        try part.removeDisappeared(from: database)
                    }
                    try database.setMeta(part.watermarkKey, stamp)
                }
            }
        }
        try withDatabase { try $0.setMeta("synced_at", stamp) }
        return try SemanticIndexDatabase.inspectStatus(
            at: databaseURL,
            now: now,
            staleAfterHours: staleAfterHours,
            scope: scopeToken == nil ? nil : slices
        )
    }

    private func embedChanged(in part: SyncPart) async throws {
        let pending = try withDatabase { try part.pendingDocuments(in: $0) }
        var start = 0
        while start < pending.count {
            let chunk = Array(pending[start..<min(start + Self.embeddingBatchSize, pending.count)])
            start += chunk.count
            let batch = try await embedTexts(chunk.map(\.canonicalPrefixedText))
            guard batch.vectors.count == chunk.count,
                  batch.vectors.allSatisfy({ $0.count == SemanticVectorSpace.dimension }) else {
                throw SmithError(
                    code: "search_embedding_invalid",
                    message: "The embedder did not return one \(SemanticVectorSpace.dimension)-dimension vector "
                        + "per text.",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: true
                )
            }
            try withDatabase { try SyncPart.store(chunk, batch: batch, in: $0) }
        }
    }

    private func withDatabase<T>(_ body: (SemanticIndexDatabase) throws -> T) throws -> T {
        try body(SemanticIndexDatabase(url: databaseURL))
    }
}

/// One fetched `(domain, account_scope)` slice of source documents on its way into the index.
private struct SyncPart {
    let domain: SearchDomainKind
    let account: String?
    let documents: [SemanticSourceDocument]

    init(domain: SearchDomainKind, account: String?, documents: [SemanticSourceDocument]) {
        self.domain = domain
        self.account = account
        // Only documents of the slice that was asked for are indexed, one per item key.
        var seen: Set<String> = []
        self.documents = documents.reversed().filter { document in
            document.domain == domain
                && (account == nil || document.accountScope.caseInsensitiveCompare(account ?? "") == .orderedSame)
                && seen.insert(document.itemKey).inserted
        }.reversed()
    }

    var watermarkKey: String {
        (["synced_at", domain.rawValue] + (account.map { [$0] } ?? [])).joined(separator: ":")
    }

    private var slice: (sql: String, bindings: [SmithSQLiteValue]) {
        SemanticIndexScope.sqlFilter([SemanticIndexScopeSlice(domain: domain, accounts: account.map { [$0] })])
    }

    /// The raw SHA-256 digest of the text that is embedded; the text itself is never stored.
    static func contentHash(_ document: SemanticSourceDocument) -> Data {
        Data(SHA256.hash(data: Data(document.canonicalPrefixedText.utf8)))
    }

    /// Documents that are new, changed, or have no vector in the index's active vector space.
    func pendingDocuments(in database: SemanticIndexDatabase) throws -> [SemanticSourceDocument] {
        let activeSpace = try database.meta("vector_space_id") ?? ""
        var current: [String: Data] = [:]
        _ = try database.query(
            "SELECT i.item_key, i.content_hash FROM index_items i "
                + "JOIN index_vectors v ON v.item_key = i.item_key AND v.vector_space_id = ? "
                + "AND v.modality = 'text' WHERE \(slice.sql)",
            [.text(activeSpace)] + slice.bindings
        ) { row in
            if let key = row.string(at: 0) { current[key] = row.data(at: 1) }
        }
        return documents.filter { current[$0.itemKey] != Self.contentHash($0) }
    }

    /// Writes one embedded batch in a single transaction.
    static func store(
        _ chunk: [SemanticSourceDocument], batch: EmbeddedTextBatch, in database: SemanticIndexDatabase
    ) throws {
        let space = SemanticVectorSpace.id(modelRevision: batch.modelID)
        try database.transaction {
            try database.adoptVectorSpace(space)
            for (document, vector) in zip(chunk, batch.vectors) {
                try database.run(
                    "INSERT INTO index_items (item_key, domain, account_scope, source_id, updated_at, content_hash) "
                        + "VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(item_key) DO UPDATE SET "
                        + "updated_at = excluded.updated_at, content_hash = excluded.content_hash",
                    [
                        .text(document.itemKey), .text(document.domain.rawValue), .text(document.accountScope),
                        .text(document.sourceID), .integer(document.updatedAt), .blob(contentHash(document))
                    ]
                )
                // A media vector of the same item stays; search ranks the mean of both.
                try database.run(
                    "DELETE FROM index_vectors WHERE item_key = ? AND modality = 'text'", [.text(document.itemKey)]
                )
                try database.run(
                    "INSERT INTO index_vectors (item_key, vector_space_id, modality, vec_768) VALUES (?, ?, 'text', ?)",
                    [.text(document.itemKey), .text(space), .blob(VectorScorer.encodeFloat32Blob(vector))]
                )
            }
        }
    }

    /// Tombstones the text of every indexed item of this slice whose source record was not in the full fetch.
    /// An item with a media vector keeps it (a photo with no caption is fetched for its pixels, not its text);
    /// live hydration removes it once the record itself is gone.
    func removeDisappeared(from database: SemanticIndexDatabase) throws {
        let fetched = Set(documents.map(\.itemKey))
        let indexed = try database.query(
            "SELECT i.item_key FROM index_items i WHERE \(slice.sql)", slice.bindings
        ) { $0.string(at: 0) }
        let gone = indexed.compactMap { $0 }.filter { !fetched.contains($0) }
        guard !gone.isEmpty else { return }
        try database.transaction {
            for itemKey in gone {
                try database.run(
                    "DELETE FROM index_vectors WHERE item_key = ? AND modality = 'text'", [.text(itemKey)]
                )
                try database.run(
                    "DELETE FROM index_items WHERE item_key = ? AND media_hash IS NULL", [.text(itemKey)]
                )
                try database.run(
                    "UPDATE index_items SET content_hash = media_hash WHERE item_key = ? AND media_hash IS NOT NULL",
                    [.text(itemKey)]
                )
            }
        }
    }
}
