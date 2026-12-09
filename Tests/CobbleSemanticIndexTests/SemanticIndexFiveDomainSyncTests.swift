import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing
@testable import cobble

@Suite("Five-domain Semantic Index sync: Photos degraded pages and retired-domain pruning")
struct SemanticIndexFiveDomainSyncTests {
    private static let stamp: Int64 = 1_790_000_000

    @Test("A degraded Photos page indexes incomplete text without pruning, and a healthy page recovers it")
    func degradedPhotosPageIsIncompleteThenRecovers() async throws {
        try await Self.withIndex { url in
            let source = PhotosSource()
            await source.serve(assets: [Self.asset("asset-b", caption: "Harbor sunset")])
            try await Self.syncPhotos(source, at: url)
            #expect(try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .photos, at: url) == [
                "asset-b": Self.stamp
            ])

            await source.serve(
                assets: [Self.asset("asset-a", caption: "Receipt")],
                warnings: ["Photos search index is unavailable; labels were omitted."]
            )
            try await Self.syncPhotos(source, at: url)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 2)
            let degraded = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .photos, at: url)
            #expect(degraded["asset-a"] == nil)
            #expect(degraded["asset-b"] == Self.stamp)
            let incomplete = try SemanticIndexDatabase.readIndexedTextTimestamps(
                domain: .photos, at: url, includingIncomplete: true
            )
            #expect(incomplete["asset-a"] == Self.stamp)

            await source.serve(assets: [Self.asset("asset-a", caption: "Receipt", text: "Total 42.00")])
            try await Self.syncPhotos(source, at: url)
            #expect(try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .photos, at: url) == [
                "asset-a": Self.stamp
            ])
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 1)
        }
    }

    @Test("A default sync with every permission granted indexes and records all five domains")
    func defaultSyncCoversAllFiveDomains() async throws {
        try await Self.withIndex { url in
            let status = try await Self.calendarSync(at: url).sync()
            #expect(status.domainCounts.keys.sorted() == SearchDomainKind.allCases.map(\.rawValue).sorted())
            #expect(status.warning == nil)
            #expect(try SemanticIndexDatabase.syncedDomains(at: url) == SearchDomainKind.allCases)
        }
    }

    @Test("Sync prunes retired mail and contacts rows and keys before writing, keeping active and future domains",
          arguments: [false, true])
    func syncPrunesRetiredDomainsOnly(rebuildFirst: Bool) async throws {
        try await Self.withIndex { url in
            _ = try SemanticIndexDatabase(url: url)
            let raw = try SmithSQLiteWritableDatabase(path: url.path)
            let seeded = [
                ("mail:work:m1", "mail", "work"), ("contacts:default:c1", "contacts", "default"),
                ("reminders:default:r1", "reminders", "default"), ("notes:default:n1", "notes", "default")
            ]
            for (key, domain, scope) in seeded {
                try raw.run(
                    "INSERT INTO index_items (item_key, domain, account_scope, source_id, updated_at, content_hash) "
                        + "VALUES (?, ?, ?, 'src', 100, x'01')",
                    [.text(key), .text(domain), .text(scope)]
                )
                try raw.run(
                    "INSERT INTO index_vectors (item_key, vector_space_id, modality, vec_768) "
                        + "VALUES (?, 's', 'text', ?)",
                    [.text(key), .blob(Data(repeating: 0, count: 8))]
                )
            }
            for key in ["synced_at:mail", "synced_at:mail:work", "synced_at:contacts", "synced_at:notes"] {
                try raw.run("INSERT INTO index_meta (key, value) VALUES (?, '2026-12-01T00:00:00Z')", [.text(key)])
            }

            let passive = try SemanticIndexDatabase.inspectStatus(at: url)
            #expect(passive.domainCounts == ["reminders": 1])
            #expect(passive.totalVectors == 1)
            #expect(try raw.integers("SELECT COUNT(*) FROM index_items") == [4])

            _ = try await Self.calendarSync(at: url).sync(requestedDomains: [.calendar], rebuildFirst: rebuildFirst)

            let domains = Set(try raw.query("SELECT domain FROM index_items") { $0.string(at: 0) }.compactMap { $0 })
            #expect(domains == ["calendar", "reminders", "notes"])
            #expect(try raw.integers("SELECT COUNT(*) FROM index_vectors") == [3])
            let keys = Set(try raw.query("SELECT key FROM index_meta WHERE key LIKE 'synced_at:%'") {
                $0.string(at: 0)
            }.compactMap { $0 })
            #expect(keys == ["synced_at:calendar", "synced_at:notes"])
        }
    }

    @Test("Sync prunes retired rows on a schema-v4 index so a reused rowid carries no stale lexical postings")
    func syncPruneClearsSchemaV4PostingsBeforeRowIDReuse() async throws {
        try await Self.withIndex { url in
            let raw = try SmithSQLiteWritableDatabase(path: url.path)
            try raw.execute(Self.schemaV4)
            try raw.run(
                "INSERT INTO index_meta (key, value) VALUES ('schema_version', ?)",
                [.text(SemanticIndexDatabase.schemaVersion)]
            )
            try raw.run(
                "INSERT INTO index_items (id, item_key, domain, account_scope, source_id, updated_at, content_hash) "
                    + "VALUES (1, 'contacts:default:c1', 'contacts', 'default', 'c1', 100, x'01')"
            )
            try raw.run("INSERT INTO index_lexical_fts (rowid, tokens) VALUES (1, 'tretiredcard0001')")

            _ = try await Self.calendarSync(at: url).sync(requestedDomains: [.calendar])

            let reused = try raw.integers("SELECT id FROM index_items WHERE domain = 'calendar'")
            #expect(reused == [1])
            let stale = try raw.integers(
                "SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH 'tretiredcard0001'"
            )
            #expect(stale.isEmpty)
            #expect(try raw.integers("SELECT COUNT(*) FROM index_items WHERE domain = 'contacts'") == [0])
        }
    }
}

extension SemanticIndexFiveDomainSyncTests {
    private static let schemaV4 = """
    PRAGMA foreign_keys = ON;
    CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE index_items (
        id INTEGER PRIMARY KEY, item_key TEXT UNIQUE NOT NULL, domain TEXT NOT NULL,
        account_scope TEXT NOT NULL, source_id TEXT NOT NULL, chunk_id TEXT NOT NULL DEFAULT '',
        span_start INTEGER, span_end INTEGER, updated_at INTEGER NOT NULL, content_hash BLOB NOT NULL,
        media_hash BLOB, text_complete INTEGER NOT NULL DEFAULT 1
    );
    CREATE TABLE index_vectors (
        item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
        vector_space_id TEXT NOT NULL, modality TEXT NOT NULL DEFAULT 'text', vec_768 BLOB NOT NULL,
        PRIMARY KEY (item_key, vector_space_id, modality)
    );
    CREATE VIRTUAL TABLE index_lexical_fts USING fts5(
        tokens, content = '', contentless_delete = 1, detail = none, tokenize = 'ascii'
    );
    CREATE TRIGGER trg_index_items_delete_fts AFTER DELETE ON index_items BEGIN
        DELETE FROM index_lexical_fts WHERE rowid = old.id;
    END;
    """

    private static func calendarSync(at url: URL) -> SemanticIndexSyncService {
        SemanticIndexSyncService(
            databaseURL: url,
            fetchDocuments: { domain in
                [SemanticSourceDocument(domain: domain, sourceID: "evt-1", updatedAt: stamp, text: "Dentist")]
            },
            embedTexts: embed
        )
    }

    @Test("Fresh domain watermark supersedes stale legacy account watermark in inspectStatus")
    func freshDomainWatermarkSupersedesLegacyAccountWatermark() async throws {
        try await Self.withIndex { url in
            _ = try await Self.calendarSync(at: url).sync(requestedDomains: [.memos])
            let raw = try SmithSQLiteWritableDatabase(path: url.path)
            try raw.run(
                "INSERT OR REPLACE INTO index_meta (key, value) VALUES ('synced_at:memos:default', ?)",
                [.text("2020-01-01T00:00:00Z")]
            )
            let status = try SemanticIndexDatabase.inspectStatus(at: url, now: Date(), staleAfterHours: 24)
            #expect(!status.stale)
            #expect(status.warning == nil)
        }
    }

    private static func syncPhotos(_ source: PhotosSource, at url: URL) async throws {
        let sources = SearchHostSources { try await source.send($0) }
        let service = SemanticIndexSyncService(
            databaseURL: url,
            planSlice: { domain in try await sources.planSlice(in: domain, indexURL: url, rebuildFirst: false) },
            embedTexts: embed
        )
        _ = try await service.sync(requestedDomains: [.photos])
    }

    fileprivate static func asset(_ id: String, caption: String, text: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(id), "caption": .string(caption),
            "creationDate": .string(SearchHostSources.isoString(epochSeconds: stamp))
        ]
        if let text {
            fields["searchLabels"] = .object(["detectedText": .array([.string(text)])])
        }
        return .object(fields)
    }

    private static func withIndex(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("semantic-index.sqlite"))
    }

    private static func embed(_ texts: [String]) async throws -> EmbeddedTextBatch {
        let vector = [Float(1)] + Array(repeating: Float(0), count: SemanticVectorSpace.dimension - 1)
        return EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in vector }, promptTokens: texts.count)
    }
}

private actor PhotosSource {
    private var assets: [JSONValue] = []
    private var warnings: [String]?

    func serve(assets: [JSONValue], warnings: [String]? = nil) {
        self.assets = assets
        self.warnings = warnings
    }

    func send(_ args: [String]) throws -> PermissionHostOneShotResult {
        var page: [String: JSONValue] = ["results": .array(assets)]
        if let warnings { page["warnings"] = .array(warnings.map(JSONValue.string)) }
        return PermissionHostOneShotResult(exitCode: 0, stdout: try JSONEncoder().encode(JSONValue.object(page)))
    }
}
