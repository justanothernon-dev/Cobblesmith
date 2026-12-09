import Foundation
import SmithMLContract
import SmithSQLite

extension SemanticIndexDatabase {
    /// Deletes retired `mail` and `contacts` rows and their `synced_at` keys in one transaction. Vectors cascade
    /// through the foreign key, and a schema-v4 delete trigger clears lexical postings in the same statement. The
    /// explicit deny-list leaves rows of domains this build does not know (such as a future `notes`) untouched.
    func pruneRetiredDomains() throws {
        try transaction {
            try run("DELETE FROM index_items WHERE domain IN ('mail', 'contacts')")
            try run(
                "DELETE FROM index_meta WHERE key IN ('synced_at:mail', 'synced_at:contacts') "
                    + "OR key LIKE 'synced_at:mail:%' OR key LIKE 'synced_at:contacts:%'"
            )
        }
    }

    /// Passive lookup of `source_id -> MAX(updated_at)` for records that already have text vectors in the active
    /// vector space. Explicit Voice Memos and Photos sync retries unchanged records with incomplete text.
    public static func readIndexedTextTimestamps(
        domain: SearchDomainKind,
        at url: URL = defaultURL(),
        includingIncomplete: Bool = false
    ) throws -> [String: Int64] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let requiresCompleteText = domain.tracksTextCompletion && !includingIncomplete
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                let required: Set<String> = ["index_meta", "index_items", "index_vectors"]
                guard try connection.tables().isSuperset(of: required) else { return [:] }
                let version = try connection.query(
                    "SELECT value FROM index_meta WHERE key = 'schema_version'"
                ) { $0.string(at: 0) }.first ?? nil
                guard version == Self.schemaVersion else { return [:] }
                if requiresCompleteText, try !connection.columns(in: "index_items").contains("text_complete") {
                    return [:]
                }
                let space = try connection.query(
                    "SELECT value FROM index_meta WHERE key = 'vector_space_id'"
                ) { $0.string(at: 0) }.first ?? nil
                guard let space, !space.isEmpty else { return [:] }
                let slice = SemanticIndexScope.sqlFilter([
                    SemanticIndexScopeSlice(domain: domain)
                ])
                var result: [String: Int64] = [:]
                _ = try connection.query(
                    "SELECT i.source_id, MAX(i.updated_at) FROM index_items i "
                        + "JOIN index_vectors v ON v.item_key = i.item_key "
                        + "AND v.vector_space_id = ? AND v.modality = 'text' "
                        + "WHERE \(slice.sql) GROUP BY i.source_id"
                        + (requiresCompleteText ? " HAVING MIN(i.text_complete) = 1" : ""),
                    bindings: [.text(space)] + slice.bindings
                ) { row in
                    if let sourceID = row.string(at: 0), let stamp = row.int64(at: 1) {
                        result[sourceID] = stamp
                    }
                }
                return result
            }
        }
    }

    /// Rewind each crossing Conversation to a complete slice boundary. Follow older overlaps too, since
    /// the same timestamp can span multiple slices and earlier syncs may have left overlapping slices.
    public static func messageReplacementStarts(overlapping cutoff: Int64, at url: URL) throws -> [String: Int64] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                let rows = try connection.query(
                    """
                    WITH RECURSIVE starts(source_id, span_start) AS (
                        SELECT source_id, span_start FROM index_items
                        WHERE domain = 'messages' AND account_scope = 'default' AND span_start < ? AND span_end >= ?
                        UNION
                        SELECT item.source_id, item.span_start FROM index_items item
                        JOIN starts ON starts.source_id = item.source_id
                        WHERE item.domain = 'messages' AND item.account_scope = 'default'
                            AND item.span_start < starts.span_start AND item.span_end >= starts.span_start
                    )
                    SELECT source_id, MIN(span_start) FROM starts GROUP BY source_id
                    """,
                    bindings: [.integer(cutoff), .integer(cutoff)]
                ) { ($0.string(at: 0), $0.int64(at: 1)) }
                return Dictionary(uniqueKeysWithValues: rows.compactMap { id, start in
                    guard let id, let start else { return nil }
                    return (id, start)
                })
            }
        }
    }
}
