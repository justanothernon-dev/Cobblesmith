import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Zero-plaintext SQLite store (`index_meta`, `index_items`, `index_vectors`, keyed-token `index_lexical_fts`) at
/// `0600` mode. Long records can store multiple slice rows (`chunk_id`, `span_start`, `span_end`) per `source_id`.
public final class SemanticIndexDatabase {
    public static let schemaVersion = "4"
    /// `index_meta` key holding `SemanticLexicalKey.check` for the key the FTS5 tokens were built with.
    public static let lexicalKeyCheckMeta = "lexical_key_check"
    public static let defaultStaleAfterHours = 24
    public static let defaultAutoSyncAfterMinutes = 15

    public let url: URL
    private let database: SmithSQLiteWritableDatabase

    public static func defaultURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        MLRuntimePaths.semanticIndexURL(home: home)
    }

    public init(url: URL = SemanticIndexDatabase.defaultURL(), allowSchemaReset: Bool = true) throws {
        self.url = url
        if !allowSchemaReset, let stored = try Self.readMetaValue("schema_version", at: url),
           stored != Self.schemaVersion {
            throw Self.schemaMismatchError(stored: stored)
        }
        database = try Self.translating { try SmithSQLiteWritableDatabase(path: url.path) }
        try Self.translating {
            // WAL and synchronous PRAGMAs must execute outside transactions; SQLite rejects them in BEGIN IMMEDIATE.
            try database.execute(Self.connectionPragmas)
            let stored = try? database.query(
                "SELECT value FROM index_meta WHERE key = 'schema_version'"
            ) { $0.string(at: 0) }.first
            if let stored, let version = stored, version != Self.schemaVersion {
                guard allowSchemaReset else { throw Self.schemaMismatchError(stored: version) }
                try recreate()
                return
            }
            try database.execute(Self.schema)
            if stored == .some(nil) || stored == nil { try stampSchemaVersion() }
        }
    }

    static func schemaMismatchError(stored: String) -> SmithError {
        SmithError(
            code: "search_index_schema_mismatch",
            message: "The Semantic Index uses schema \(stored), but this build requires schema \(schemaVersion).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble search index rebuild.",
            retrySafe: true
        )
    }

    /// Reads the index without creating, migrating, or writing it, so `cobble doctor` stays passive.
    public static func inspectStatus(
        at url: URL = SemanticIndexDatabase.defaultURL(),
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) throws -> SearchIndexStatus {
        try inspectStatus(at: url, now: now, staleAfterHours: staleAfterHours, scope: nil)
    }

    /// Passive metadata lookup used by incremental sync cursors without creating an empty index file.
    public static func readMetaValue(_ key: String, at url: URL = defaultURL()) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                guard try connection.tables().contains("index_meta") else { return nil }
                let stored = try connection.query(
                    "SELECT value FROM index_meta WHERE key = ?", bindings: [.text(key)]
                ) { $0.string(at: 0) }
                return stored.first ?? nil
            }
        }
    }

    /// Passive list of domains already initialized in the index so unscoped auto-sync refreshes only active domains.
    public static func syncedDomains(at url: URL = defaultURL()) throws -> [SearchDomainKind] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                guard try isInitialized(connection) else { return [] }
                var present = Set(try connection.query("SELECT DISTINCT domain FROM index_items") {
                    $0.string(at: 0)
                }.compactMap { $0 })
                _ = try connection.query("SELECT key FROM index_meta WHERE key LIKE 'synced_at:%'") { row in
                    if let key = row.string(at: 0), let name = key.split(separator: ":").dropFirst().first {
                        present.insert(String(name))
                    }
                }
                return SearchDomainKind.allCases.filter { present.contains($0.rawValue) }
            }
        }
    }

    /// Returns `true` only when an initialized index exists on disk and any slice in `domains`/`account` has not
    /// been synced within `maxAgeMinutes`. Returns `false` when no index exists yet so `search_index_not_ready` fires.
    public static func needsAutoSync(
        domains: [SearchDomainKind],
        account: String? = nil,
        at url: URL = defaultURL(),
        now: Date = Date(),
        maxAgeMinutes: Int = defaultAutoSyncAfterMinutes
    ) throws -> Bool {
        guard maxAgeMinutes > 0, FileManager.default.fileExists(atPath: url.path) else { return false }
        return try translating {
            try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                guard try isInitialized(connection) else { return false }
                var meta: [String: String] = [:]
                _ = try connection.query(
                    "SELECT key, value FROM index_meta WHERE key = 'synced_at' OR key LIKE 'synced_at:%'"
                ) { row in
                    if let key = row.string(at: 0) { meta[key] = row.string(at: 1) }
                }
                let threshold = TimeInterval(maxAgeMinutes * 60)
                let formatter = ISO8601DateFormatter()
                for domain in domains {
                    let specific = account.map { "synced_at:\(domain.rawValue):\($0)" }
                    let raw = specific.flatMap { meta[$0] } ?? meta["synced_at:\(domain.rawValue)"] ?? meta["synced_at"]
                    guard let raw, let stamp = formatter.date(from: raw) else { return true }
                    if now.timeIntervalSince(stamp) > threshold { return true }
                }
                return false
            }
        }
    }

    /// As `inspectStatus`, optionally restricting distinct source counts to `scope` when supplied.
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
                    "SELECT i.domain, COUNT(DISTINCT i.account_scope || ':' || i.source_id) "
                        + "FROM index_items i WHERE \(filter.sql) GROUP BY i.domain",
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
                    syncedAt: scope == nil ? meta["synced_at"] : effectiveSyncedAt,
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
            try integers(
                "SELECT COUNT(DISTINCT account_scope || ':' || source_id) FROM index_items WHERE domain = ?",
                [.text($0.rawValue)]
            )
        } ?? integers("SELECT COUNT(DISTINCT domain || ':' || account_scope || ':' || source_id) FROM index_items")
        return Int(counted.first ?? 0)
    }

    /// Drops every table and recreates the empty schema.
    public func rebuild() throws {
        try Self.translating { try recreate() }
    }
}

// MARK: - Internal access for sync and query services

extension SemanticIndexDatabase {
    static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    func run(_ sql: String, _ bindings: [SmithSQLiteValue] = []) throws {
        try Self.translating { try database.run(sql, bindings) }
    }

    func integers(_ sql: String, _ bindings: [SmithSQLiteValue] = []) throws -> [Int64] {
        try Self.translating { try database.integers(sql, bindings) }
    }

    func query<T>(
        _ sql: String, _ bindings: [SmithSQLiteValue] = [], map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        try Self.translating { try database.query(sql, bindings: bindings, map: map) }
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

    /// Replaces one item's keyed-token postings by its stable `id` (an empty list only clears them) inside the
    /// caller's text-publishing transaction.
    func replaceLexicalPostings(itemID: Int64, tokens: [String]) throws {
        try run("DELETE FROM index_lexical_fts WHERE rowid = ?", [.integer(itemID)])
        guard !tokens.isEmpty else { return }
        try run(
            "INSERT INTO index_lexical_fts (rowid, tokens) VALUES (?, ?)",
            [.integer(itemID), .text(tokens.joined(separator: " "))]
        )
    }

    /// Removes one slice row; its vectors and keyed-token postings go with it.
    func deleteItem(_ itemKey: String) throws {
        try run("DELETE FROM index_items WHERE item_key = ?", [.text(itemKey)])
    }

    /// Removes every slice row of a deleted source record; vectors cascade automatically.
    func deleteSource(domain: SearchDomainKind, accountScope: String, sourceID: String) throws {
        try run(
            "DELETE FROM index_items WHERE domain = ? AND account_scope COLLATE NOCASE = ? AND source_id = ?",
            [.text(domain.rawValue), .text(accountScope), .text(sourceID)]
        )
    }

    /// Removes slices at or after `from` for one source record (used when retractions empty a Messages window).
    func deleteSourceWindow(
        domain: SearchDomainKind, accountScope: String, sourceID: String, from start: Int64
    ) throws {
        try run(
            "DELETE FROM index_items WHERE domain = ? AND account_scope COLLATE NOCASE = ? "
                + "AND source_id = ? AND COALESCE(span_start, 0) >= ?",
            [.text(domain.rawValue), .text(accountScope), .text(sourceID), .integer(start)]
        )
    }

    /// Folds the WAL back into the `0600` main database file after a sync run completes.
    func checkpointWAL() throws {
        try Self.translating { try database.execute("PRAGMA wal_checkpoint(TRUNCATE)") }
    }

    /// Refuses to mix vector spaces in one index, then records `space` as the active one.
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
    private static let connectionPragmas = "PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;"

    private static let schema = """
    CREATE TABLE IF NOT EXISTS index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS index_items (
        id INTEGER PRIMARY KEY, item_key TEXT UNIQUE NOT NULL, domain TEXT NOT NULL, account_scope TEXT NOT NULL,
        source_id TEXT NOT NULL, chunk_id TEXT NOT NULL DEFAULT '', span_start INTEGER, span_end INTEGER,
        updated_at INTEGER NOT NULL, content_hash BLOB NOT NULL, media_hash BLOB,
        text_complete INTEGER NOT NULL DEFAULT 0
    );
    CREATE INDEX IF NOT EXISTS idx_index_items_domain_account ON index_items(domain, account_scope);
    CREATE INDEX IF NOT EXISTS idx_index_items_domain_source ON index_items(domain, account_scope, source_id);
    CREATE TABLE IF NOT EXISTS index_vectors (
        item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
        vector_space_id TEXT NOT NULL, modality TEXT NOT NULL DEFAULT 'text', vec_768 BLOB NOT NULL,
        PRIMARY KEY (item_key, vector_space_id, modality)
    );
    CREATE VIRTUAL TABLE IF NOT EXISTS index_lexical_fts USING fts5(
        tokens, content = '', contentless_delete = 1, detail = none, tokenize = 'ascii'
    );
    CREATE TRIGGER IF NOT EXISTS trg_index_items_delete_fts AFTER DELETE ON index_items BEGIN
        DELETE FROM index_lexical_fts WHERE rowid = old.id;
    END;
    """

    private func recreate() throws {
        try database.transaction {
            try database.execute(
                "DROP TABLE IF EXISTS index_lexical_fts; DROP TABLE IF EXISTS index_vectors; "
                    + "DROP TABLE IF EXISTS index_items; DROP TABLE IF EXISTS index_meta;"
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

    private static func isInitialized(_ connection: SmithSQLiteConnection) throws -> Bool {
        guard try connection.tables().isSuperset(of: ["index_meta", "index_items", "index_vectors"]) else {
            return false
        }
        let version = try connection.query(
            "SELECT value FROM index_meta WHERE key = 'schema_version'"
        ) { $0.string(at: 0) }.first ?? nil
        guard version == Self.schemaVersion else { return false }
        return try !connection.query("SELECT 1 FROM index_vectors LIMIT 1") { _ in true }.isEmpty
    }

    private static func oldestWatermark(
        meta: [String: String],
        scope: [SemanticIndexScopeSlice]?,
        counts: [String: Int]
    ) -> String? {
        let allowedByDomain: [String: Set<String>?] = scope.map { slices in
            Dictionary(
                slices.map { ($0.domain.rawValue, $0.accounts.map { Set($0.map { $0.lowercased() }) }) },
                uniquingKeysWith: { first, _ in first }
            )
        } ?? Dictionary(uniqueKeysWithValues: counts.keys.map { ($0, nil) })
        let sliceKeys = meta.keys.filter { key in
            guard key.hasPrefix("synced_at:") else { return false }
            let parts = key.split(separator: ":", maxSplits: 2)
            guard parts.count >= 2 else { return false }
            let domain = String(parts[1])
            guard let accountFilter = allowedByDomain[domain], (counts[domain] ?? 0) > 0 else { return false }
            if let accounts = accountFilter {
                return parts.count == 3 && accounts.contains(parts[2].lowercased())
            }
            return true
        }
        let formatter = ISO8601DateFormatter()
        let dated = sliceKeys.compactMap { key -> (String, Date)? in
            guard let raw = meta[key], let parsed = formatter.date(from: raw) else { return nil }
            return (raw, parsed)
        }
        if let oldest = dated.min(by: { $0.1 < $1.1 }) { return oldest.0 }
        return scope == nil ? (meta["synced_at"] ?? meta["media_synced_at"]) : nil
    }

    private static func staleWarning(syncedAt: String?, now: Date, staleAfterHours: Int) -> String? {
        guard let syncedAt, let synced = ISO8601DateFormatter().date(from: syncedAt),
              now.timeIntervalSince(synced) > TimeInterval(staleAfterHours * 3_600) else { return nil }
        return "The Semantic Index was last synced at \(syncedAt), more than \(staleAfterHours) hours ago. "
            + "Run cobble search index sync."
    }

    static func translating<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as SmithSQLiteError {
            let busy: Bool
            if case .busy = error { busy = true } else { busy = false }
            throw SmithError(
                code: busy ? "search_index_busy" : "search_index_unavailable",
                message: "The local Semantic Index could not be accessed: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: busy ? "Wait for the other cobble search command to finish."
                    : "Run cobble search index rebuild if the file is damaged.",
                retrySafe: true
            )
        }
    }
}
