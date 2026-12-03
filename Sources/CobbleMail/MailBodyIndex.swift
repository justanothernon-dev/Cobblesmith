// Contentless FTS5 body index adapted from mp-consulting/apple-mail-mcp (MIT License), modified for Cobblesmith.

import Darwin
import Foundation
import SmithCore
import SmithSQLite

/// The Cobblesmith-owned full-body search index. It stores no Email text, only keyed hashes:
///
/// - each Email is the set of its distinct word tokens and adjacent-pair (bigram) tokens, with no
///   positions (`detail = none`) and no content (`content = ''`);
/// - `vocab` maps hashed prefixes to the hashed words starting with them, so a keyword expands to word
///   tokens, while a quoted phrase matches through its bigrams.
///
/// Mail's row IDs only grow, so each Mail Account keeps a watermark: every Email up to it was either
/// indexed or queued in `pending` until Mail downloads its body.
struct MailBodyIndex: Sendable {
    static let schemaVersion: Int64 = 1
    private static let writers = NSLock()
    private static let schema = """
    PRAGMA journal_mode = WAL;
    PRAGMA synchronous = NORMAL;
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value) WITHOUT ROWID;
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
        return Self(url: url, key: MailBodyIndexKey.provider(home: home))
    }

    static func accountKey(_ accountID: String) -> String { accountID.lowercased() }
    static func watermarkKey(_ accountID: String) -> String { "watermark:" + accountKey(accountID) }

    /// Passive: reads counters only and never asks for the key.
    func status() -> MailBodyIndexStatus {
        guard let state = try? read({ try State($0) }), state.integer("schema_version") == Self.schemaVersion else {
            return .absent
        }
        return MailBodyIndexStatus(present: true, storeVersion: state.text("store_version"),
                                   watermarkRowId: state.highestWatermark, pendingCount: state.pending)
    }

    /// Row IDs of the Emails matching every term. The caller still intersects them with its permitted
    /// Mailboxes inside the Envelope Index, so an ID from another Mail Account never becomes a result.
    func candidates(_ terms: [MailBodyTerm], storeVersion: String, accountIDs: [String]) throws -> [Int64] {
        guard Self.isRegularFile(url.path), let key = try key(false) else { throw MailBodyIndexError.notReady }
        let tokens = MailBodyTokens(key: key)
        return try read { database in
            let state = try State(database)
            guard state.matches(storeVersion: storeVersion, tokens: tokens),
                  accountIDs.allSatisfy({ state.integer(Self.watermarkKey($0)) != nil }) else {
                throw MailBodyIndexError.notReady
            }
            var matches: Set<Int64>?
            // Smallest groups first: the intersection shrinks fastest.
            let groups = try Self.groups(terms, tokens: tokens, database: database)
            for group in groups.sorted(by: { $0.count < $1.count }) {
                let rowIDs = try Self.rowIDs(matchingAny: group, database: database)
                matches = matches?.intersection(rowIDs) ?? rowIDs
                if matches?.isEmpty != false { return [] }
            }
            return (matches ?? []).sorted()
        }
    }

    /// Opens the index for writing. An index from another schema, Mail store version or key cannot answer
    /// anything, so its files are deleted (not emptied, which would leave old pages behind) and rebuilt.
    func update<T>(storeVersion: String, _ body: (MailBodyIndexWriter) throws -> T) throws -> T {
        Self.writers.lock()
        defer { Self.writers.unlock() }
        guard let key = try key(true) else { throw MailBodyIndexKeychain.unavailable }
        let tokens = MailBodyTokens(key: key)
        try prepareDirectory()
        let current = try? read { try State($0).matches(storeVersion: storeVersion, tokens: tokens) }
        if current != true { remove() }
        if !FileManager.default.fileExists(atPath: url.path) {
            let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: owner) else {
                throw MailBodyIndexError.unavailable
            }
        }
        let database = try MailBodyIndexDatabase(path: url.path)
        try database.execute(Self.schema)
        let identity: [(String, SmithSQLiteValue)] = [
            ("schema_version", .integer(Self.schemaVersion)), ("store_version", .text(storeVersion)),
            ("key_check", .integer(tokens.check))
        ]
        for (name, value) in identity {
            try database.run("INSERT OR IGNORE INTO meta (key, value) VALUES (?, ?)", [.text(name), value])
        }
        protect()
        defer { protect() }
        return try body(MailBodyIndexWriter(database: database, tokens: tokens))
    }

    func remove() {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: url.path + suffix)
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
        do {
            let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: owner)
            try FileManager.default.setAttributes(owner, ofItemAtPath: directory.path)
        } catch {
            throw MailBodyIndexError.unavailable
        }
    }

    /// Owner-only files, kept out of backups: the index is rebuilt from Mail's own store.
    private func protect() {
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directory = url.deletingLastPathComponent()
        try? directory.setResourceValues(excluded)
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path + suffix)
            var file = URL(fileURLWithPath: url.path + suffix)
            try? file.setResourceValues(excluded)
        }
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    /// Each group holds alternatives. An Email must contain one token of every group.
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

    private static func rowIDs(matchingAny group: [UInt64], database: SmithSQLiteConnection) throws -> Set<Int64> {
        var rowIDs = Set<Int64>()
        for start in stride(from: 0, to: group.count, by: 500) {
            let match = group[start..<min(start + 500, group.count)]
                .map { "\"" + MailBodyTokens.text($0) + "\"" }.joined(separator: " OR ")
            try database.forEachRow("SELECT rowid FROM body_fts WHERE body_fts MATCH ?", bindings: [.text(match)]) {
                if let rowID = $0.int64(at: 0) { rowIDs.insert(rowID) }
            }
        }
        return rowIDs
    }

    private struct State {
        private var values: [String: SmithSQLiteValue] = [:]
        private(set) var pending = 0

        init(_ database: SmithSQLiteConnection) throws {
            var values: [String: SmithSQLiteValue] = [:]
            try database.forEachRow("SELECT key, value FROM meta") { row in
                if let key = row.string(at: 0) { values[key] = row.value(at: 1) }
            }
            self.values = values
            pending = try database.query("SELECT COUNT(*) FROM pending") { $0.int(at: 0) ?? 0 }.first ?? 0
        }

        var highestWatermark: Int64 {
            values.keys.filter { $0.hasPrefix("watermark:") }.compactMap(integer).max() ?? 0
        }

        func integer(_ key: String) -> Int64? {
            if case let .integer(value) = values[key] { return value }
            return nil
        }

        func text(_ key: String) -> String? {
            if case let .text(value) = values[key] { return value }
            return nil
        }

        func matches(storeVersion: String, tokens: MailBodyTokens) -> Bool {
            integer("schema_version") == MailBodyIndex.schemaVersion && text("store_version") == storeVersion
                && integer("key_check") == tokens.check
        }
    }
}

/// One transaction's worth of index changes.
struct MailBodyIndexBatch {
    var documents: [MailBodyDocument] = []
    /// Emails whose body is not readable on disk yet, with their Mail Account ID.
    var missing: [Int64: String] = [:]
    /// Pending Emails that no longer exist in Mail's store.
    var gone: [Int64] = []
    /// The highest row ID seen per Mail Account.
    var watermarks: [String: Int64] = [:]
}

final class MailBodyIndexWriter {
    let tokens: MailBodyTokens
    private let database: MailBodyIndexDatabase
    /// Words whose prefixes this writer already stored, so each word reaches `vocab` once per run.
    private var knownWords: Set<UInt64> = []

    init(database: MailBodyIndexDatabase, tokens: MailBodyTokens) {
        self.database = database
        self.tokens = tokens
    }

    /// The watermark of every account, starting at zero for an account the index has not seen.
    func watermarks(_ accountIDs: [String]) throws -> [String: Int64] {
        var result: [String: Int64] = [:]
        for accountID in accountIDs {
            let key = SmithSQLiteValue.text(MailBodyIndex.watermarkKey(accountID))
            try database.run("INSERT OR IGNORE INTO meta (key, value) VALUES (?, 0)", [key])
            let stored = try database.integers("SELECT value FROM meta WHERE key = ?", [key])
            result[MailBodyIndex.accountKey(accountID)] = stored.first ?? 0
        }
        return result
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
