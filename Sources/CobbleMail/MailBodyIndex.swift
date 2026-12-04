// Contentless FTS5 body index adapted from mp-consulting/apple-mail-mcp (MIT License), modified for Cobblesmith.

import Darwin
import Foundation
import SmithCore
import SmithSQLite

/// The Cobblesmith-owned full-body search index. It stores no Email text, only keyed hashes:
///
/// - each Email is the set of its distinct word tokens and adjacent-pair (bigram) tokens, with no
///   positions (`detail = none`) and no content (`content = ''`);
/// - `docs` binds each indexed row ID to its Mail Account so FTS5 queries filter by permitted accounts inside SQLite;
/// - `vocab` maps hashed prefixes to the hashed words starting with them, so a keyword expands to word
///   tokens, while a quoted phrase matches through its bigrams.
struct MailBodyIndex: Sendable {
    static let schemaVersion: Int64 = 2
    private static let writers = NSLock()
    private static let schema = """
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS docs (rowid INTEGER PRIMARY KEY, account TEXT NOT NULL);
    CREATE INDEX IF NOT EXISTS docs_account_index ON docs (account);
    CREATE TABLE IF NOT EXISTS pending (rowid INTEGER PRIMARY KEY, account TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS vocab (
        prefix INTEGER NOT NULL, word INTEGER NOT NULL, PRIMARY KEY (prefix, word)) WITHOUT ROWID;
    CREATE VIRTUAL TABLE IF NOT EXISTS body_fts USING fts5(
        tokens, content = '', contentless_delete = 1, detail = none, tokenize = 'ascii');
    """

    let url: URL
    let key: MailBodyIndexKey.Provider

    static func live() -> Self {
        let home = SmithPaths.homeDirectoryURL()
        let url = home.appendingPathComponent("Library/Application Support/Cobblesmith/mail/body-index.sqlite")
        return Self(url: url, key: MailBodyIndexKey.provider(home: home, indexURL: url))
    }

    static func accountKey(_ accountID: String) -> String { accountID.lowercased() }
    static func watermarkKey(_ accountID: String) -> String { "watermark:" + accountKey(accountID) }

    /// Passive: reads counters only and never asks for the key.
    func status(accountIDs: [String]? = nil) -> MailBodyIndexStatus {
        guard let state = try? read({ try State($0, accountIDs: accountIDs) }),
              state.integer("schema_version") == Self.schemaVersion else {
            return .absent
        }
        return MailBodyIndexStatus(present: true, storeVersion: state.text("store_version"),
                                   watermarkRowId: state.highestWatermark, pendingCount: state.pending)
    }

    /// Row IDs of Emails matching every term within `accountIDs`, filtered inside SQLite before materialization.
    func candidates(
        _ terms: [MailBodyTerm], storeVersion: String, storeIdentity: String? = nil, accountIDs: [String]
    ) throws -> [Int64] {
        guard Self.isRegularFile(url.path), let key = try key(false) else { throw MailBodyIndexError.notReady }
        let tokens = MailBodyTokens(key: key)
        let normalizedAccounts = accountIDs.map(Self.accountKey)
        let accountsJSON = try JSONEncoder().encode(normalizedAccounts)
        return try read { database in
            let state = try State(database, accountIDs: nil)
            guard state.matches(storeVersion: storeVersion, storeIdentity: storeIdentity, tokens: tokens),
                  !normalizedAccounts.isEmpty,
                  normalizedAccounts.allSatisfy({ state.integer("watermark:" + $0) != nil }) else {
                throw MailBodyIndexError.notReady
            }
            var matches: Set<Int64>?
            let groups = try Self.groups(terms, tokens: tokens, database: database)
            for group in groups.sorted(by: { $0.count < $1.count }) {
                let rowIDs = try Self.rowIDs(matchingAny: group, accountsJSON: accountsJSON, database: database)
                matches = matches?.intersection(rowIDs) ?? rowIDs
                if matches?.isEmpty != false { return [] }
            }
            return (matches ?? []).sorted()
        }
    }

    /// Opens the index for writing. Checks the key before deleting any existing index files.
    func update<T>(
        storeVersion: String, storeIdentity: String? = nil, resetAll: Bool = false,
        _ body: (MailBodyIndexWriter) throws -> T
    ) throws -> T {
        Self.writers.lock()
        defer { Self.writers.unlock() }
        guard let key = try key(true) else { throw MailBodyIndexKeychain.unavailable }
        let tokens = MailBodyTokens(key: key)
        try prepareDirectory()
        let expectedIdentity = storeIdentity ?? storeVersion
        let inspection = resetAll ? .mismatch
            : try inspect(storeVersion: storeVersion, storeIdentity: expectedIdentity, tokens: tokens)
        if inspection != .current { try remove() }
        if !FileManager.default.fileExists(atPath: url.path) {
            let descriptor = open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw MailBodyIndexError.unavailable }
            close(descriptor)
        } else {
            guard Self.isRegularFile(url.path) else { throw MailBodyIndexError.unavailable }
        }
        let database = try MailBodyIndexDatabase(path: url.path)
        try database.execute(Self.schema)
        let identity: [(String, SmithSQLiteValue)] = [
            ("schema_version", .integer(Self.schemaVersion)),
            ("store_version", .text(storeVersion)),
            ("store_identity", .text(expectedIdentity)),
            ("key_check", .integer(tokens.check))
        ]
        for (name, value) in identity {
            try database.run("INSERT OR IGNORE INTO meta (key, value) VALUES (?, ?)", [.text(name), value])
        }
        try protect()
        let result = try body(MailBodyIndexWriter(database: database, tokens: tokens))
        try protect()
        return result
    }

    /// Removes every index file, sidecars first so a partial failure never leaves them beside a fresh index,
    /// failing before the index is reopened if any file stays behind.
    func remove() throws {
        for suffix in ["-wal", "-shm", "-journal", ""] where unlink(url.path + suffix) != 0 && errno != ENOENT {
            throw MailBodyIndexError.unavailable
        }
    }

    private enum Inspection { case absent, current, mismatch }

    /// Tells a missing index apart from a confirmed identity, key or schema mismatch. Failing to read the
    /// metadata is neither: it throws so a temporary fault never removes a usable index.
    private func inspect(storeVersion: String, storeIdentity: String, tokens: MailBodyTokens) throws -> Inspection {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            guard errno == ENOENT else { throw MailBodyIndexError.unavailable }
            return .absent
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw MailBodyIndexError.unavailable }
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: url.path) { database in
                let tables = try database.query(
                    "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'meta'"
                ) { $0.int(at: 0) ?? 0 }
                guard tables.first == 1 else { return .mismatch }
                let state = try State(database, accountIDs: nil, countingPending: false)
                return state.matches(storeVersion: storeVersion, storeIdentity: storeIdentity, tokens: tokens)
                    ? .current : .mismatch
            }
        } catch {
            throw MailBodyIndexError.unavailable
        }
    }

    private func read<T>(_ body: (SmithSQLiteConnection) throws -> T) throws -> T {
        guard Self.isRegularFile(url.path) else { throw MailBodyIndexError.notReady }
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: url.path, body)
        } catch let error as SmithError {
            throw error
        } catch {
            throw MailBodyIndexError.notReady
        }
    }

    private func prepareDirectory() throws {
        let directory = url.deletingLastPathComponent()
        var info = stat()
        if lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw MailBodyIndexError.unavailable
        }
        do {
            let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: owner)
            try FileManager.default.setAttributes(owner, ofItemAtPath: directory.path)
        } catch {
            throw MailBodyIndexError.unavailable
        }
    }

    /// Owner-only files, kept out of backups: failures propagate rather than silently succeeding unprotected.
    private func protect() throws {
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directory = url.deletingLastPathComponent()
        do {
            try directory.setResourceValues(excluded)
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
                let targetPath = url.path + suffix
                guard Self.isRegularFile(targetPath), chmod(targetPath, 0o600) == 0 else {
                    throw MailBodyIndexError.unavailable
                }
                var file = URL(fileURLWithPath: targetPath)
                try file.setResourceValues(excluded)
            }
        } catch let error as SmithError {
            throw error
        } catch {
            throw MailBodyIndexError.unavailable
        }
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private static func groups(
        _ terms: [MailBodyTerm], tokens: MailBodyTokens, database: SmithSQLiteConnection
    ) throws -> [[UInt64]] {
        var groups: [[UInt64]] = []
        for term in terms {
            switch term {
            case let .word(word): groups.append([tokens.word(word)])
            case let .phrase(words): groups += zip(words, words.dropFirst()).map { [tokens.bigram($0, $1)] }
            case let .prefix(prefix):
                let hashed = Int64(bitPattern: tokens.prefix(prefix.prefix(MailBodyTokens.maximumPrefix)))
                groups.append(try database.query("SELECT word FROM vocab WHERE prefix = ?",
                                                 bindings: [.integer(hashed)]) {
                    UInt64(bitPattern: $0.int64(at: 0) ?? 0)
                })
            }
        }
        return groups
    }

    private static func rowIDs(
        matchingAny group: [UInt64], accountsJSON: Data, database: SmithSQLiteConnection
    ) throws -> Set<Int64> {
        var rowIDs = Set<Int64>()
        let sql = """
        SELECT body_fts.rowid FROM body_fts JOIN docs ON docs.rowid = body_fts.rowid
        WHERE body_fts MATCH ? AND docs.account IN (SELECT value FROM json_each(CAST(? AS TEXT)))
        """
        for start in stride(from: 0, to: group.count, by: 500) {
            let match = group[start..<min(start + 500, group.count)]
                .map { "\"" + MailBodyTokens.text($0) + "\"" }.joined(separator: " OR ")
            try database.forEachRow(sql, bindings: [.text(match), .blob(accountsJSON)]) {
                if let rowID = $0.int64(at: 0) { rowIDs.insert(rowID) }
            }
        }
        return rowIDs
    }

    private struct State {
        private var values: [String: SmithSQLiteValue] = [:]
        private let scopedAccounts: Set<String>?
        private(set) var pending = 0

        init(_ database: SmithSQLiteConnection, accountIDs: [String]?, countingPending: Bool = true) throws {
            var values: [String: SmithSQLiteValue] = [:]
            try database.forEachRow("SELECT key, value FROM meta") { row in
                if let key = row.string(at: 0) { values[key] = row.value(at: 1) }
            }
            self.values = values
            if !countingPending {
                scopedAccounts = nil
            } else if let accountIDs {
                let normalized = Set(accountIDs.map(MailBodyIndex.accountKey))
                scopedAccounts = normalized
                let json = try JSONEncoder().encode(Array(normalized))
                pending = try database.query(
                    "SELECT COUNT(*) FROM pending WHERE account IN (SELECT value FROM json_each(CAST(? AS TEXT)))",
                    bindings: [.blob(json)]
                ) { $0.int(at: 0) ?? 0 }.first ?? 0
            } else {
                scopedAccounts = nil
                pending = try database.query("SELECT COUNT(*) FROM pending") { $0.int(at: 0) ?? 0 }.first ?? 0
            }
        }

        var highestWatermark: Int64 {
            let keys = values.keys.filter { key in
                guard key.hasPrefix("watermark:") else { return false }
                guard let scopedAccounts else { return true }
                return scopedAccounts.contains(String(key.dropFirst("watermark:".count)))
            }
            return keys.compactMap(integer).max() ?? 0
        }

        func integer(_ key: String) -> Int64? {
            if case let .integer(value) = values[key] { return value }
            return nil
        }

        func text(_ key: String) -> String? {
            if case let .text(value) = values[key] { return value }
            return nil
        }

        func matches(storeVersion: String, storeIdentity: String?, tokens: MailBodyTokens) -> Bool {
            let identityOK = storeIdentity == nil || text("store_identity") == storeIdentity
            return integer("schema_version") == MailBodyIndex.schemaVersion
                && text("store_version") == storeVersion && identityOK && integer("key_check") == tokens.check
        }
    }
}

/// One transaction's worth of index changes.
struct MailBodyIndexBatch {
    var documents: [MailBodyDocument] = []
    var missing: [Int64: String] = [:]
    var gone: [Int64] = []
    var watermarks: [String: Int64] = [:]
}

final class MailBodyIndexWriter {
    let tokens: MailBodyTokens
    private let database: MailBodyIndexDatabase
    private var knownWords: Set<UInt64> = []

    init(database: MailBodyIndexDatabase, tokens: MailBodyTokens) {
        self.database = database
        self.tokens = tokens
    }

    /// Reads stored watermarks without persisting 0 before a source read succeeds.
    func watermarks(_ accountIDs: [String]) throws -> [String: Int64] {
        var result: [String: Int64] = [:]
        for accountID in accountIDs {
            let key = SmithSQLiteValue.text(MailBodyIndex.watermarkKey(accountID))
            let stored = try database.integers("SELECT value FROM meta WHERE key = ?", [key])
            result[MailBodyIndex.accountKey(accountID)] = stored.first ?? 0
        }
        return result
    }

    func markCovered(_ accountIDs: [String]) throws {
        try database.transaction {
            for accountID in accountIDs {
                let key = SmithSQLiteValue.text(MailBodyIndex.watermarkKey(accountID))
                try database.run("INSERT OR IGNORE INTO meta (key, value) VALUES (?, 0)", [key])
            }
        }
    }

    func clearAccounts(_ accountIDs: [String]) throws {
        try database.transaction {
            for accountID in accountIDs {
                let account = MailBodyIndex.accountKey(accountID)
                let rows = try database.integers("SELECT rowid FROM docs WHERE account = ?", [.text(account)])
                for rowID in rows {
                    try database.run("DELETE FROM body_fts WHERE rowid = ?", [.integer(rowID)])
                }
                try database.run("DELETE FROM docs WHERE account = ?", [.text(account)])
                try database.run("DELETE FROM pending WHERE account = ?", [.text(account)])
                try database.run("DELETE FROM meta WHERE key = ?", [.text(MailBodyIndex.watermarkKey(accountID))])
            }
        }
    }

    func pending(_ accountIDs: [String]) throws -> [Int64] {
        try accountIDs.flatMap {
            try database.integers("SELECT rowid FROM pending WHERE account = ? ORDER BY rowid",
                                  [.text(MailBodyIndex.accountKey($0))])
        }
    }

    func write(_ batch: MailBodyIndexBatch) throws {
        try database.transaction {
            for document in batch.documents { try write(document) }
            for (rowID, accountID) in batch.missing {
                try database.run("INSERT OR IGNORE INTO pending (rowid, account) VALUES (?, ?)",
                                 [.integer(rowID), .text(MailBodyIndex.accountKey(accountID))])
            }
            for rowID in batch.gone { try database.run("DELETE FROM pending WHERE rowid = ?", [.integer(rowID)]) }
            for (accountID, rowID) in batch.watermarks {
                try database.run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)",
                                 [.text(MailBodyIndex.watermarkKey(accountID)), .integer(rowID)])
            }
        }
    }

    private func write(_ document: MailBodyDocument) throws {
        let rowID = SmithSQLiteValue.integer(document.rowID)
        try database.run("DELETE FROM body_fts WHERE rowid = ?", [rowID])
        try database.run("INSERT OR REPLACE INTO docs (rowid, account) VALUES (?, ?)",
                         [rowID, .text(MailBodyIndex.accountKey(document.accountID))])
        let hashes = Array(document.words.values) + document.bigrams
        if !hashes.isEmpty {
            let text = hashes.map(MailBodyTokens.text).joined(separator: " ")
            try database.run("INSERT INTO body_fts (rowid, tokens) VALUES (?, ?)", [rowID, .text(text)])
        }
        for (word, hash) in document.words where knownWords.insert(hash).inserted {
            for prefix in tokens.prefixes(of: word) {
                try database.run("INSERT OR IGNORE INTO vocab (prefix, word) VALUES (?, ?)",
                                 [.integer(Int64(bitPattern: prefix)), .integer(Int64(bitPattern: hash))])
            }
        }
        try database.run("DELETE FROM pending WHERE rowid = ?", [rowID])
    }
}
