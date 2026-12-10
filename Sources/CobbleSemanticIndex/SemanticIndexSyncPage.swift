import CryptoKit
import Foundation
import SmithMLContract
import SmithSQLite

/// One streamed page of documents for a `(domain, account_scope)` slice.
struct SyncPage {
    private static let sourcePredicate = "domain = ? AND account_scope COLLATE NOCASE = ? AND source_id = ?"

    let domain: SearchDomainKind
    let account: String?
    let documents: [SemanticSourceDocument]

    init(domain: SearchDomainKind, account: String?, documents: [SemanticSourceDocument]) {
        self.domain = domain
        self.account = account
        var seen: Set<String> = []
        self.documents = documents.reversed().filter { document in
            document.domain == domain
                && (account == nil || document.accountScope.caseInsensitiveCompare(account ?? "") == .orderedSame)
                && seen.insert(document.itemKey).inserted
        }.reversed()
    }

    static func contentHash(_ document: SemanticSourceDocument) -> Data {
        let titleTag = document.title.map { "1:\($0.utf8.count):\($0)" } ?? "0"
        return Data(SHA256.hash(data: Data("\(titleTag)\u{0}\(document.canonicalPrefixedText)".utf8)))
    }

    func beginWrite(in database: SemanticIndexDatabase) throws -> [SemanticSourceDocument] {
        if domain.tracksTextCompletion {
            try database.transaction {
                for source in replacementGroups.values.compactMap(\.first) {
                    try database.run(
                        "UPDATE index_items SET text_complete = 0 WHERE \(Self.sourcePredicate) AND text_complete = 1",
                        Self.sourceBindings(source)
                    )
                }
            }
        }
        return try pendingDocuments(in: database)
    }

    private func pendingDocuments(in database: SemanticIndexDatabase) throws -> [SemanticSourceDocument] {
        let activeSpace = try database.meta("vector_space_id") ?? ""
        guard !activeSpace.isEmpty, !documents.isEmpty else { return documents }
        let preserved = try Self.indexedFallbackSources(documents, in: database)
        let candidates = documents.filter { $0.textComplete || !preserved.contains(Self.sourceKey($0)) }
        let keys = candidates.map(\.itemKey)
        var current: [String: Data] = [:]
        var start = 0
        while start < keys.count {
            let batch = Array(keys[start..<min(start + 200, keys.count)])
            start += batch.count
            let placeholders = SemanticIndexScope.placeholders(batch.count)
            _ = try database.query(
                "SELECT i.item_key, i.content_hash FROM index_items i "
                    + "JOIN index_vectors v ON v.item_key = i.item_key AND v.vector_space_id = ? "
                    + "AND v.modality = 'text' WHERE i.item_key IN (\(placeholders))",
                [.text(activeSpace)] + batch.map(SmithSQLiteValue.text)
            ) { row in
                if let key = row.string(at: 0) { current[key] = row.data(at: 1) }
            }
        }
        return candidates.filter { current[$0.itemKey] != Self.contentHash($0) }
    }

    /// Publishes each document's text vector and replaces its keyed-token postings in one transaction, so an
    /// edited item stops matching its old words. A `nil` key (exact-word matching off) only clears postings.
    static func store(
        _ chunk: [SemanticSourceDocument], batch: EmbeddedTextBatch, in database: SemanticIndexDatabase,
        lexicalKey: SemanticLexicalKey? = nil
    ) throws {
        let space = SemanticVectorSpace.id(modelRevision: batch.modelID)
        try database.transaction {
            // Another sync can publish source text while this one waits for its embeddings.
            let preserved = try Self.indexedFallbackSources(chunk, in: database)
            let pending = zip(chunk, batch.vectors).filter { doc, _ in
                doc.textComplete || !preserved.contains(Self.sourceKey(doc))
            }
            guard !pending.isEmpty else { return }
            try database.adoptVectorSpace(space)
            for (doc, vector) in pending {
                let sql = "INSERT INTO index_items (item_key, domain, account_scope, source_id, chunk_id, "
                    + "span_start, span_end, updated_at, content_hash, text_complete) "
                    + "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
                    + "ON CONFLICT(item_key) DO UPDATE SET chunk_id = excluded.chunk_id, "
                    + "span_start = excluded.span_start, span_end = excluded.span_end, "
                    + "updated_at = excluded.updated_at, content_hash = excluded.content_hash, "
                    + "text_complete = excluded.text_complete RETURNING id"
                let itemIDs = try database.integers(sql, [
                    .text(doc.itemKey), .text(doc.domain.rawValue), .text(doc.accountScope), .text(doc.sourceID),
                    .text(doc.chunkID), doc.spanStart.map(SmithSQLiteValue.integer) ?? .null,
                    doc.spanEnd.map(SmithSQLiteValue.integer) ?? .null, .integer(doc.updatedAt),
                    .blob(contentHash(doc)), .integer(doc.textComplete && !doc.domain.tracksTextCompletion ? 1 : 0)
                ])
                if let itemID = itemIDs.first {
                    let tokens = lexicalKey.map { $0.tokens(in: lexicalText(doc)) } ?? []
                    try database.replaceLexicalPostings(itemID: itemID, tokens: tokens)
                }
                let delSQL = "DELETE FROM index_vectors WHERE item_key = ? AND modality = 'text'"
                try database.run(delSQL, [.text(doc.itemKey)])
                try database.run(
                    "INSERT INTO index_vectors (item_key, vector_space_id, modality, vec_768) VALUES (?, ?, 'text', ?)",
                    [.text(doc.itemKey), .text(space), .blob(VectorScorer.encodeFloat32Blob(vector))]
                )
            }
        }
    }

    /// The words an item is found by: its title and its text, the same plaintext its vector embeds.
    static func lexicalText(_ document: SemanticSourceDocument) -> String {
        [document.title ?? "", document.text].joined(separator: "\n")
    }

    func finishWrite(
        in database: SemanticIndexDatabase, replaceWindowStart: SemanticSlicePlan.ReplacementStart?
    ) throws {
        let groups = replacementGroups
        guard !groups.isEmpty else { return }
        if domain == .messages, replaceWindowStart == nil { return }
        try database.transaction {
            // Publish completion only for records with every planned text vector in the active space.
            let pendingSources = domain.tracksTextCompletion
                ? Set(try pendingDocuments(in: database).map(Self.sourceKey)) : []
            for (key, group) in groups where !pendingSources.contains(key) {
                guard let sample = group.first else { continue }
                let kept = Set(group.map(\.itemKey))
                var sql = "SELECT item_key FROM index_items WHERE \(Self.sourcePredicate)"
                var bindings = Self.sourceBindings(sample)
                if domain == .messages,
                   let windowStart = replaceWindowStart?(sample.sourceID), windowStart > Int64.min {
                    sql += " AND COALESCE(span_start, 0) >= ?"
                    bindings.append(.integer(windowStart))
                }
                let existing = try database.query(sql, bindings) { $0.string(at: 0) }.compactMap { $0 }
                for itemKey in existing where !kept.contains(itemKey) {
                    try Self.deleteTextModality(itemKey: itemKey, in: database)
                }
                try Self.finalizeMetadata(group, markTextComplete: domain.tracksTextCompletion, in: database)
            }
        }
    }

    private var replacementGroups: [String: [SemanticSourceDocument]] {
        let groups = Dictionary(grouping: documents, by: Self.sourceKey)
        guard domain.tracksTextCompletion else { return groups }
        return groups.filter { $0.value.allSatisfy(\.textComplete) }
    }

    private static func indexedFallbackSources(
        _ documents: [SemanticSourceDocument], in database: SemanticIndexDatabase
    ) throws -> Set<String> {
        let fallbacks = documents.filter { $0.domain.tracksTextCompletion && !$0.textComplete }
        let groups = Dictionary(grouping: fallbacks, by: sourceKey)
        let sql = "SELECT 1 FROM index_items WHERE \(sourcePredicate) AND EXISTS ("
            + "SELECT 1 FROM index_vectors v WHERE v.item_key = index_items.item_key AND v.modality = 'text' "
            + "AND v.vector_space_id = (SELECT value FROM index_meta WHERE key = 'vector_space_id')) LIMIT 1"
        return Set(try groups.compactMap { key, group in
            guard let source = group.first else { return nil }
            let matches = try database.query(sql, sourceBindings(source)) { _ in true }
            return matches.isEmpty ? nil : key
        })
    }

    private static func sourceKey(_ document: SemanticSourceDocument) -> String {
        "\(document.accountScope.lowercased())\u{0}\(document.sourceID)"
    }

    private static func sourceBindings(_ document: SemanticSourceDocument) -> [SmithSQLiteValue] {
        [.text(document.domain.rawValue), .text(document.accountScope), .text(document.sourceID)]
    }

    private static func finalizeMetadata(
        _ documents: [SemanticSourceDocument], markTextComplete: Bool, in database: SemanticIndexDatabase
    ) throws {
        let sql = markTextComplete
            ? "UPDATE index_items SET updated_at = ?, span_start = ?, span_end = ?, text_complete = 1 "
                + "WHERE item_key = ?"
            : "UPDATE index_items SET updated_at = ?, span_start = ?, span_end = ? WHERE item_key = ?"
        for doc in documents {
            try database.run(
                sql,
                [.integer(doc.updatedAt), doc.spanStart.map(SmithSQLiteValue.integer) ?? .null,
                 doc.spanEnd.map(SmithSQLiteValue.integer) ?? .null, .text(doc.itemKey)]
            )
        }
    }

    static func removeDisappearedSources(
        domain: SearchDomainKind, account: String?, activeIDs: Set<String>, in database: SemanticIndexDatabase
    ) throws {
        let slice = SemanticIndexScope.sqlFilter([
            SemanticIndexScopeSlice(domain: domain, accounts: account.map { [$0] })
        ])
        let indexed = try database.query(
            "SELECT i.item_key, i.source_id FROM index_items i WHERE \(slice.sql)", slice.bindings
        ) { ($0.string(at: 0), $0.string(at: 1)) }
        let goneKeys = indexed.compactMap { key, sourceID -> String? in
            guard let key, let sourceID, !activeIDs.contains(sourceID) else { return nil }
            return key
        }
        guard !goneKeys.isEmpty else { return }
        try database.transaction {
            for itemKey in goneKeys { try deleteTextModality(itemKey: itemKey, in: database) }
        }
    }

    private static func deleteTextModality(itemKey: String, in database: SemanticIndexDatabase) throws {
        // A media item keeps its row (so the delete trigger never fires) but loses the text's postings.
        try database.run(
            "DELETE FROM index_lexical_fts WHERE rowid = (SELECT id FROM index_items WHERE item_key = ?)",
            [.text(itemKey)]
        )
        try database.run("DELETE FROM index_vectors WHERE item_key = ? AND modality = 'text'", [.text(itemKey)])
        try database.run("DELETE FROM index_items WHERE item_key = ? AND media_hash IS NULL", [.text(itemKey)])
        try database.run(
            "UPDATE index_items SET content_hash = media_hash WHERE item_key = ? AND media_hash IS NOT NULL",
            [.text(itemKey)]
        )
    }
}
