@testable import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import SmithTestSupport
import Testing

@Suite("Semantic Index Five-Domain Pruning Acceptance Lock")
struct SemanticIndexPruningAcceptanceLockTests {
    private struct SeedRow {
        let key: String
        let domain: String
        let scope: String
        let sourceID: String
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("MCSM-03a: SearchDomainKind narrows to five active domains and updates text chunker constant")
    func fiveDomainEnumAndChunkerContract() {
        #expect(
            SearchDomainKind.allCases.map(\.rawValue) == [
                "messages", "memos", "photos", "calendar", "reminders"
            ]
        )
        #expect(SearchDomainKind.defaultSyncDomains == SearchDomainKind.allCases)
        #expect(SearchDomainKind.memos.tracksTextCompletion)
        #expect(SearchDomainKind.photos.tracksTextCompletion)
        #expect(!SearchDomainKind.messages.tracksTextCompletion)
        #expect(!SearchDomainKind.calendar.tracksTextCompletion)
        #expect(!SearchDomainKind.reminders.tracksTextCompletion)
        #expect(SemanticDocumentChunker.defaultMaxTextChars == 3_600)
    }

    @Test("MCSM-03b: CLI rejects retired --domain mail/contacts and removed --account with exit 2")
    func cliRejectsRetiredDomainsAndAccountFlag() async throws {
        let bin = try await locateCobbleBinary()
        let cases: [[String]] = [
            ["search", "dinner", "--domain", "mail"],
            ["search", "dinner", "--domain", "contacts"],
            ["search", "dinner", "--account", "work"],
            ["search", "index", "sync", "--domain", "mail"],
            ["search", "index", "sync", "--domain", "contacts"],
            ["search", "index", "sync", "--account", "work"]
        ]
        for args in cases {
            let output = try await TestProcess.run(executable: bin, arguments: args)
            #expect(output.exitCode == 2, "Expected exit 2 for `cobble \(args.joined(separator: " "))`")
        }
    }

    @Test("MCSM-04a/b: Passive inspectStatus hides retired domains and pruneRetiredDomains removes only mail/contacts")
    func passiveStatusExcludesRetiredAndPruneDeletesOnlyMailAndContacts() throws {
        let dir = try makeTempDir(prefix: "semantic-prune-lock")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("semantic-index.sqlite")
        let database = try SemanticIndexDatabase(url: dbURL)
        let raw = try seedRetiredAndActiveRows(at: dbURL)

        let passiveBefore = try SemanticIndexDatabase.inspectStatus(at: dbURL)
        #expect(passiveBefore.domainCounts["mail"] == nil)
        #expect(passiveBefore.domainCounts["contacts"] == nil)
        #expect(passiveBefore.domainCounts["messages"] == 1)
        #expect(passiveBefore.totalVectors == 1)

        try database.pruneRetiredDomains()

        let remainingItems = Set(
            try raw.query("SELECT domain FROM index_items") { $0.string(at: 0) }.compactMap { $0 }
        )
        #expect(remainingItems == ["messages", "notes"])
        let remainingVectors = try raw.query("SELECT COUNT(*) FROM index_vectors") { $0.int(at: 0) ?? 0 }.first
        #expect(remainingVectors == 2)
        let remainingMeta = Set(
            try raw.query("SELECT key FROM index_meta WHERE key LIKE 'synced_at:%'") { $0.string(at: 0) }
                .compactMap { $0 }
        )
        #expect(remainingMeta == ["synced_at:messages", "synced_at:notes"])
    }

    @Test("MCSM-04c: pruneRetiredDomains clears schema-v4 FTS5 postings on reused rowid")
    func pruneRetiredDomainsClearsSchemaV4LexicalPostingsOnReusedRowID() throws {
        let dir = try makeTempDir(prefix: "semantic-v4-fts-lock")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("semantic-index.sqlite")
        let raw = try seedSchemaV4FTSDatabase(at: dbURL)

        let database = try SemanticIndexDatabase(url: dbURL, allowSchemaReset: false)
        try database.pruneRetiredDomains()

        try raw.run(
            """
            INSERT INTO index_items (id, item_key, domain, account_scope, source_id, updated_at, content_hash)
            VALUES (1, 'messages:default:msg1', 'messages', 'default', 'msg1', 200, ?)
            """,
            [.blob(Data([5, 6, 7, 8]))]
        )
        try raw.run("INSERT INTO index_lexical_fts (rowid, tokens) VALUES (1, 'tactivemsg000001')")

        let staleHits = try raw.query(
            "SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH 'tretiredmail0001'"
        ) { $0.int64(at: 0) }
        let activeHits = try raw.query(
            "SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH 'tactivemsg000001'"
        ) { $0.int64(at: 0) }
        #expect(staleHits.isEmpty)
        #expect(activeHits == [1])
    }

    @Test("MCSM-18: Search and sibling Shipped Skills drop retired Mail/Contacts search claims")
    func shippedSkillsReflectFiveDomainSearch() throws {
        let searchSkill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/search/SKILL.md"),
            encoding: .utf8
        )
        #expect(!searchSkill.contains("Apple Mail"))
        #expect(!searchSkill.contains("--account"))
        for domain in ["messages", "memos", "photos", "calendar", "reminders"] {
            #expect(searchSkill.contains(domain), "skills/search/SKILL.md should mention \(domain)")
        }
        let contactsSkill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/contacts/SKILL.md"),
            encoding: .utf8
        )
        #expect(!contactsSkill.contains("cobble search --domain contacts"))
    }

    private func seedRetiredAndActiveRows(at dbURL: URL) throws -> SmithSQLiteWritableDatabase {
        let raw = try SmithSQLiteWritableDatabase(path: dbURL.path)
        try raw.execute("PRAGMA foreign_keys = ON;")
        let vec = Data(repeating: 0, count: 16)
        let hash = Data([1, 2, 3, 4])
        let rows = [
            SeedRow(key: "mail:work:m1", domain: "mail", scope: "work", sourceID: "m1"),
            SeedRow(key: "contacts:default:c1", domain: "contacts", scope: "default", sourceID: "c1"),
            SeedRow(key: "messages:default:msg1", domain: "messages", scope: "default", sourceID: "msg1"),
            SeedRow(key: "notes:default:n1", domain: "notes", scope: "default", sourceID: "n1")
        ]
        for row in rows {
            try raw.run(
                """
                INSERT INTO index_items (item_key, domain, account_scope, source_id, updated_at, content_hash)
                VALUES (?, ?, ?, ?, 100, ?)
                """,
                [.text(row.key), .text(row.domain), .text(row.scope), .text(row.sourceID), .blob(hash)]
            )
            try raw.run(
                """
                INSERT INTO index_vectors (item_key, vector_space_id, modality, vec_768)
                VALUES (?, 'space-1', 'text', ?)
                """,
                [.text(row.key), .blob(vec)]
            )
        }
        let metaKeys = [
            "synced_at:mail", "synced_at:mail:work", "synced_at:contacts",
            "synced_at:contacts:home", "synced_at:messages", "synced_at:notes"
        ]
        for metaKey in metaKeys {
            try raw.run(
                "INSERT OR REPLACE INTO index_meta (key, value) VALUES (?, '2026-12-09T00:00:00Z')",
                [.text(metaKey)]
            )
        }
        return raw
    }

    private func seedSchemaV4FTSDatabase(at dbURL: URL) throws -> SmithSQLiteWritableDatabase {
        let raw = try SmithSQLiteWritableDatabase(path: dbURL.path)
        try raw.execute("PRAGMA foreign_keys = ON;")
        try raw.execute(
            """
            CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE index_items (
                id INTEGER PRIMARY KEY,
                item_key TEXT UNIQUE NOT NULL,
                domain TEXT NOT NULL,
                account_scope TEXT NOT NULL,
                source_id TEXT NOT NULL,
                chunk_id TEXT NOT NULL DEFAULT '',
                span_start INTEGER,
                span_end INTEGER,
                updated_at INTEGER NOT NULL,
                content_hash BLOB NOT NULL,
                media_hash BLOB,
                text_complete INTEGER NOT NULL DEFAULT 1
            );
            CREATE TABLE index_vectors (
                item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
                vector_space_id TEXT NOT NULL,
                modality TEXT NOT NULL DEFAULT 'text',
                vec_768 BLOB NOT NULL,
                PRIMARY KEY (item_key, vector_space_id, modality)
            );
            CREATE VIRTUAL TABLE index_lexical_fts USING fts5(
                tokens, content = '', contentless_delete = 1, detail = none, tokenize = 'ascii'
            );
            CREATE TRIGGER trg_index_items_delete_fts AFTER DELETE ON index_items BEGIN
                DELETE FROM index_lexical_fts WHERE rowid = old.id;
            END;
            """
        )
        let schemaVersion = SemanticIndexDatabase.schemaVersion
        try raw.run(
            "INSERT INTO index_meta (key, value) VALUES ('schema_version', ?)",
            [.text(schemaVersion)]
        )
        try raw.run(
            """
            INSERT INTO index_items (id, item_key, domain, account_scope, source_id, updated_at, content_hash)
            VALUES (1, 'mail:default:m1', 'mail', 'default', 'm1', 100, ?)
            """,
            [.blob(Data([1, 2, 3, 4]))]
        )
        try raw.run("INSERT INTO index_lexical_fts (rowid, tokens) VALUES (1, 'tretiredmail0001')")
        return raw
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func locateCobbleBinary() async throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble"),
            repoRoot.appendingPathComponent(".build/debug/cobble")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        _ = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["swift", "build", "--product", "cobble"],
            workingDirectory: repoRoot
        )
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw SmithError(code: "missing_cobble_bin", message: "Could not locate built cobble binary")
    }
}
