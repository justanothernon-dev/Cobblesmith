import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Three-table zero-plaintext SQLite store (`index_meta`, `index_items`, `index_vectors`) at `0600` mode. An
/// item holds a `text` vector, a `media` vector, or both; search ranks the normalized mean of an item's vectors.
public final class SemanticIndexDatabase {
    public static let schemaVersion = "2"
    public static let defaultStaleAfterHours = 24

    public let url: URL
    public var sqlObserver: ((String, [SmithSQLiteValue]) -> Void)?
    private let database: SmithSQLiteWritableDatabase

    public static func defaultURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        MLRuntimePaths.semanticIndexURL(home: home)
    }

    public init(url: URL = SemanticIndexDatabase.defaultURL()) throws {
        self.url = url
        database = try Self.translating { try SmithSQLiteWritableDatabase(path: url.path) }
        try Self.translating {
            try database.execute(Self.schema)
            // An unreadable version row is an incompatible layout, the same as a different version.
            let stored = try? database.query(
                "SELECT value FROM index_meta WHERE key = 'schema_version'"
            ) { $0.string(at: 0) }.first
            if stored == .some(nil) || stored == nil {
                try stampSchemaVersion()
            } else if stored != Self.schemaVersion {
                try recreate()
            }
        }
    }

    /// Reads the index without creating, migrating or writing it, so `cobble doctor` stays passive.
    public static func inspectStatus(
        at url: URL = SemanticIndexDatabase.defaultURL(),
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) throws -> SearchIndexStatus {
        try inspectStatus(at: url, now: now, staleAfterHours: staleAfterHours, scope: nil)
    }

    /// As above, counting only the rows inside `scope` when the caller holds a Scope Token.
    package static func inspectStatus(
        at url: URL,
        now: Date,
        staleAfterHours: Int,
        scope: [SemanticIndexScopeSlice]?
    ) throws -> SearchIndexStatus {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return SearchIndexStatus(present: false, path: url.path)
        }
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                guard try connection.tables().isSuperset(of: ["index_meta", "index_items", "index_vectors"]) else {
                    return SearchIndexStatus(present: true, path: url.path)
                }
                var meta: [String: String] = [:]
                _ = try connection.query(
                    "SELECT key, value FROM index_meta WHERE key IN ('vector_space_id', 'synced_at', 'media_synced_at')"
                        + " OR key LIKE 'synced_at:%'"
                ) { row in
                    if let key = row.string(at: 0) { meta[key] = row.string(at: 1) }
                }
                let filter = scope.map(SemanticIndexScope.sqlFilter) ?? (sql: "(1)", bindings: [])
                var counts: [String: Int] = [:]
                _ = try connection.query(
                    "SELECT i.domain, COUNT(*) FROM index_items i WHERE \(filter.sql) GROUP BY i.domain",
                    bindings: filter.bindings
                ) { row in
                    if let domain = row.string(at: 0) { counts[domain] = row.int(at: 1) ?? 0 }
                }
                let vectors = try connection.query(
                    "SELECT COUNT(*) FROM index_vectors v JOIN index_items i ON i.item_key = v.item_key "
                        + "WHERE \(filter.sql)",
                    bindings: filter.bindings
                ) { $0.int(at: 0) ?? 0 }.first ?? 0
                let effectiveSyncedAt = oldestWatermark(meta: meta, scope: scope, counts: counts)
                let warning = staleWarning(syncedAt: effectiveSyncedAt, now: now, staleAfterHours: staleAfterHours)
                return SearchIndexStatus(
                    present: true,
                    path: url.path,
                    vectorSpaceId: meta["vector_space_id"],
                    syncedAt: meta["synced_at"],
                    domainCounts: counts,
                    totalVectors: vectors,
                    stale: warning != nil,
                    warning: warning
                )
            }
        }
    }

    public func itemCount(domain: SearchDomainKind? = nil) throws -> Int {
        let counted = try domain.map {
            try integers("SELECT COUNT(*) FROM index_items WHERE domain = ?", [.text($0.rawValue)])
        } ?? integers("SELECT COUNT(*) FROM index_items")
        return Int(counted.first ?? 0)
    }

    /// Drops every table and recreates the empty schema.
    public func rebuild() throws {
        try Self.translating { try recreate() }
    }
}

// MARK: - Internal access for the sync and query services

extension SemanticIndexDatabase {
    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    func run(_ sql: String, _ bindings: [SmithSQLiteValue] = []) throws {
        sqlObserver?(sql, bindings)
        try Self.translating { try database.run(sql, bindings) }
    }

    func integers(_ sql: String, _ bindings: [SmithSQLiteValue] = []) throws -> [Int64] {
        sqlObserver?(sql, bindings)
        return try Self.translating { try database.integers(sql, bindings) }
    }

    func query<T>(
        _ sql: String, _ bindings: [SmithSQLiteValue] = [], map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        sqlObserver?(sql, bindings)
        return try Self.translating { try database.query(sql, bindings: bindings, map: map) }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try Self.translating { try database.transaction(body) }
    }

    func meta(_ key: String) throws -> String? {
        try query("SELECT value FROM index_meta WHERE key = ?", [.text(key)]) { $0.string(at: 0) }.first ?? nil
    }

    func setMeta(_ key: String, _ value: String) throws {
        try run(
            "INSERT INTO index_meta (key, value) VALUES (?, ?) "
                + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(key), .text(value)]
        )
    }

    /// Removes one item; its vectors go with it through the foreign key.
    func deleteItem(_ itemKey: String) throws {
        try run("DELETE FROM index_items WHERE item_key = ?", [.text(itemKey)])
    }

    /// Refuses to mix vector spaces in one index, then records `space` as the active one. Call it inside the
    /// transaction that writes the vectors.
    func adoptVectorSpace(_ space: String) throws {
        if let active = try meta("vector_space_id"), active != space,
           try integers("SELECT COUNT(*) FROM index_vectors").first ?? 0 > 0 {
            throw SmithError(
                code: "search_index_vector_space_mismatch",
                message: "The Semantic Index holds vectors from \(active), but the embedder now produces \(space).",
                exitCode: .usageError,
                remediation: "Run cobble search index rebuild."
            )
        }
        try setMeta("vector_space_id", space)
    }
}

// MARK: - Schema and error translation

extension SemanticIndexDatabase {
    private static let schema = """
    CREATE TABLE IF NOT EXISTS index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS index_items (
        item_key TEXT PRIMARY KEY,
        domain TEXT NOT NULL,
        account_scope TEXT NOT NULL,
        source_id TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        content_hash BLOB NOT NULL,
        media_hash BLOB
    );
    CREATE INDEX IF NOT EXISTS idx_index_items_domain_account ON index_items(domain, account_scope);
    CREATE TABLE IF NOT EXISTS index_vectors (
        item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
        vector_space_id TEXT NOT NULL,
        modality TEXT NOT NULL DEFAULT 'text',
        vec_768 BLOB NOT NULL,
        PRIMARY KEY (item_key, vector_space_id, modality)
    );
    """

    private func recreate() throws {
        try database.transaction {
            try database.execute(
                "DROP TABLE IF EXISTS index_vectors; DROP TABLE IF EXISTS index_items; "
                    + "DROP TABLE IF EXISTS index_meta;"
            )
            try database.execute(Self.schema)
            try stampSchemaVersion()
        }
    }

    private func stampSchemaVersion() throws {
        try database.run(
            "INSERT OR REPLACE INTO index_meta (key, value) VALUES ('schema_version', ?)",
            [.text(Self.schemaVersion)]
        )
    }

    private static func oldestWatermark(
        meta: [String: String],
        scope: [SemanticIndexScopeSlice]?,
        counts: [String: Int]
    ) -> String? {
        let activeDomains = scope.map { Set($0.map { $0.domain.rawValue }) } ?? Set(counts.keys)
        let sliceKeys = meta.keys.filter { key in
            guard key.hasPrefix("synced_at:") else { return false }
            let parts = key.split(separator: ":")
            guard parts.count >= 2 else { return false }
            return activeDomains.contains(String(parts[1])) && (counts[String(parts[1])] ?? 0) > 0
        }
        let formatter = ISO8601DateFormatter()
        let dated = sliceKeys.compactMap { key -> (String, Date)? in
            guard let raw = meta[key], let parsed = formatter.date(from: raw) else { return nil }
            return (raw, parsed)
        }
        if let oldest = dated.min(by: { $0.1 < $1.1 }) {
            return oldest.0
        }
        return meta["synced_at"] ?? meta["media_synced_at"]
    }

    private static func staleWarning(syncedAt: String?, now: Date, staleAfterHours: Int) -> String? {
        guard let syncedAt, let synced = ISO8601DateFormatter().date(from: syncedAt),
              now.timeIntervalSince(synced) > TimeInterval(staleAfterHours * 3_600) else { return nil }
        return "The Semantic Index was last synced at \(syncedAt), more than \(staleAfterHours) hours ago. "
            + "Run cobble search index sync."
    }

    /// A SQLite failure on Cobblesmith's own index reads as the index being unavailable.
    static func translating<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as SmithSQLiteError {
            let busy: Bool
            if case .busy = error { busy = true } else { busy = false }
            throw SmithError(
                code: "search_index_unavailable",
                message: busy
                    ? "The Semantic Index is busy with another command."
                    : "The Semantic Index could not be read or updated.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: busy ? "Try again in a moment." : "Run cobble search index rebuild.",
                retrySafe: busy
            )
        }
    }
}
