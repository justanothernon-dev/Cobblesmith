// swiftlint:disable file_length
@testable import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing

@Suite("Semantic Index Schema v4 keyed exact-word matching")
struct SemanticIndexLexicalFTS5Tests {
    static let keyA = SemanticLexicalKey(hex: String(repeating: "ab", count: 32))!
    static let keyB = SemanticLexicalKey(hex: String(repeating: "cd", count: 32))!
    static let model = "model-v4"

    @Test("Keyed tokens fold case, diacritics and width, hash distinct single words, and depend on the key")
    func keyedTokensFoldAndHash() {
        let tokens = Self.keyA.tokens(in: "Café CAFE cafe ｃａｆｅ résumé-2026")
        #expect(tokens.count == 3)
        #expect(tokens == ["cafe", "resume", "2026"].map(Self.keyA.token))
        #expect(tokens.allSatisfy { $0.count == 17 && $0.hasPrefix("t") && $0.dropFirst().allSatisfy(\.isHexDigit) })
        #expect(Self.keyB.tokens(in: "cafe") != Self.keyA.tokens(in: "cafe"))
        #expect(Self.keyA.check.count == 64 && Self.keyA.check != Self.keyB.check)
        #expect(Self.keyA.tokens(in: "?! ... --").isEmpty)
        #expect(SemanticLexicalKey(hex: "ab") == nil)
        #expect(SemanticLexicalKey(hex: String(repeating: "\u{FF10}", count: 64)) == nil)
    }

    @Test("The fixture key needs both an alternate HOME and an index outside the real home")
    func fixtureKeyNeedsAlternateHomeAndIndexPath() throws {
        let real = URL(fileURLWithPath: "/private/var/tmp/semantic-fixture-owner", isDirectory: true)
        let alternate = URL(fileURLWithPath: "/private/tmp/semantic-fixture-home", isDirectory: true)
        let environment = [SemanticLexicalKey.environmentName: String(repeating: "ab", count: 32)]
        func provider(home: URL, index: URL, env: [String: String] = environment) -> SemanticLexicalKey.Provider? {
            SemanticLexicalKey.fixtureProvider(home: home, indexURL: index, environment: env, realHome: real)
        }
        let fixtureIndex = alternate.appendingPathComponent("semantic-index.sqlite")
        let realIndex = real.appendingPathComponent("Library/semantic-index.sqlite")
        #expect(try provider(home: alternate, index: fixtureIndex)?(false) == Self.keyA)
        #expect(provider(home: real, index: fixtureIndex) == nil)
        #expect(provider(home: alternate, index: realIndex) == nil)
        #expect(provider(home: alternate, index: fixtureIndex, env: [:]) == nil)
        let malformed = provider(
            home: alternate, index: fixtureIndex, env: [SemanticLexicalKey.environmentName: "zz"]
        )
        #expect(throws: SmithError.self) { _ = try malformed?(false) }
    }

    @Test("Exact words reorder by reciprocal rank, keep cosine scores, and leave meaning-only queries unchanged")
    func exactWordsFuseByReciprocalRank() async throws {
        try await Self.withIndex { url in
            try await Self.sync(Self.rankingDocuments, at: url)
            let observed = SQLLog()
            let query = Self.query(url, key: Self.keyA, observed: observed)

            let exact = try await query.search(query: "invoice 4471", requestedDomains: [.calendar])
            #expect(exact.results.map(\.id) == ["event-b", "event-a", "event-c"])
            let scores = Dictionary(uniqueKeysWithValues: exact.results.map { ($0.id, $0.score) })
            #expect(abs((scores["event-b"] ?? 0) - 0.6) < 1e-6)
            #expect(abs((scores["event-a"] ?? 0) - 1.0) < 1e-6)
            #expect(observed.statements.contains { $0.contains("MATCH") })

            let partial = try await query.search(query: "invoice zebra", requestedDomains: [.calendar])
            #expect(partial.results.map(\.id) == ["event-a", "event-b", "event-c"])

            observed.reset()
            let noWords = try await query.search(query: "?! ...", requestedDomains: [.calendar])
            #expect(noWords.results.map(\.id) == ["event-a", "event-b", "event-c"])
            #expect(!observed.statements.contains { $0.contains("MATCH") })

            let meaningOnly = try await Self.query(url, key: nil).search(
                query: "invoice 4471", requestedDomains: [.calendar]
            )
            #expect(meaningOnly.results.map(\.id) == ["event-a", "event-b", "event-c"])
            #expect(meaningOnly.results.map(\.score) == partial.results.map(\.score))
        }
    }

    @Test("Scoped searches exclude exact-word hits outside the requested domain")
    func scopedSearchExcludesOtherDomains() async throws {
        try await Self.withIndex { url in
            let reminder = SemanticSourceDocument(
                domain: .reminders, sourceID: "rem-1", updatedAt: 1, title: "Invoice", text: "Pay invoice 4471"
            )
            try await Self.sync(Self.rankingDocuments + [reminder], at: url, domains: [.calendar, .reminders])
            let page = try await Self.query(url, key: Self.keyA).search(
                query: "invoice 4471", requestedDomains: [.calendar]
            )
            #expect(page.results.map(\.domain) == ["calendar", "calendar", "calendar"])
            #expect(page.results.first?.id == "event-b")
            let everything = try await Self.query(url, key: Self.keyA).search(query: "invoice 4471")
            #expect(Set(everything.results.prefix(2).map(\.id)) == ["event-b", "rem-1"])
        }
    }

    @Test("A re-synced edit replaces postings, empty text clears them, and preserved complete text keeps them")
    func editsReplacePostingsTransactionally() async throws {
        try await Self.withIndex { url in
            func event(_ text: String) -> SemanticSourceDocument {
                SemanticSourceDocument(domain: .calendar, sourceID: "event-1", updatedAt: 1, text: text)
            }
            try await Self.sync([event("alpha harbor")], at: url)
            #expect(try Self.matches("alpha", at: url).count == 1)

            try await Self.sync([event("bravo harbor")], at: url)
            #expect(try Self.matches("alpha", at: url).isEmpty)
            #expect(try Self.matches("bravo harbor", at: url).count == 1)

            try await Self.sync([event("")], at: url)
            #expect(try Self.matches("harbor", at: url).isEmpty)
            #expect(try Self.lexicalRowIDs(at: url).isEmpty)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).totalVectors == 1)

            let complete = SemanticSourceDocument(domain: .memos, sourceID: "memo-1", updatedAt: 1, text: "gate twelve")
            let fallback = SemanticSourceDocument(
                domain: .memos, sourceID: "memo-1", updatedAt: 1, text: "Untitled", textComplete: false
            )
            try await Self.sync([complete], at: url, domains: [.memos])
            try await Self.sync([fallback], at: url, domains: [.memos])
            #expect(try Self.matches("gate", at: url).count == 1)
            #expect(try Self.matches("untitled", at: url).isEmpty)
        }
    }

    @Test("Pruning, a media item's text removal, and a full rebuild leave no orphan postings")
    func deletePathsLeaveNoOrphanPostings() async throws {
        try await Self.withIndex { url in
            let first = SemanticSourceDocument(domain: .calendar, sourceID: "event-1", updatedAt: 1, text: "alpha")
            let second = SemanticSourceDocument(domain: .calendar, sourceID: "event-2", updatedAt: 1, text: "bravo")
            try await Self.sync([first, second], at: url)
            #expect(try Self.lexicalRowIDs(at: url).count == 2)
            try await Self.sync([first], at: url)
            #expect(try Self.matches("bravo", at: url).isEmpty)
            #expect(try Self.lexicalRowIDs(at: url).count == 1)

            try await Self.ingestMedia(sourceID: "asset-1", at: url)
            let caption = SemanticSourceDocument(domain: .photos, sourceID: "asset-1", updatedAt: 1, text: "lighthouse")
            try await Self.sync([caption], at: url, domains: [.photos])
            #expect(try Self.matches("lighthouse", at: url).count == 1)
            try await Self.sync([], at: url, domains: [.photos])
            #expect(try Self.matches("lighthouse", at: url).isEmpty)
            #expect(try SemanticIndexDatabase.inspectStatus(at: url).domainCounts["photos"] == 1)

            let replacement = SemanticSourceDocument(
                domain: .calendar, sourceID: "event-3", updatedAt: 1, text: "delta"
            )
            _ = try await Self.service([replacement], at: url, key: Self.keyA).sync(rebuildFirst: true)
            #expect(try Self.matches("alpha", at: url).isEmpty)
            #expect(try Self.lexicalRowIDs(at: url).count == 1)
        }
    }

    @Test("A locked Keychain leaves a v3 index untouched; an unlocked one upgrades it to Schema v4")
    func lockedKeychainLeavesV3IndexIntact() async throws {
        try await Self.withIndex { url in
            try Self.writeV3Index(at: url)
            let locked: SemanticLexicalKey.Provider = { _ in
                throw SemanticLexicalKey.lockedError(operation: "The Semantic Index was left unchanged.")
            }
            let event = SemanticSourceDocument(domain: .calendar, sourceID: "event-1", updatedAt: 1, text: "alpha")
            let error = await #expect(throws: SmithError.self) {
                _ = try await Self.service([event], at: url, key: nil, provider: locked)
                    .sync(requestedDomains: [.calendar])
            }
            #expect(error?.code == "search_index_key_locked")
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "3")
            let tables = try SmithSQLiteDatabase.withSnapshot(at: url.path) { try $0.tables() }
            #expect(!tables.contains("index_lexical_fts"))
            let legacyRows = try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                try connection.query("SELECT item_key FROM index_items") { $0.string(at: 0) }
            }
            #expect(legacyRows == ["calendar:default:legacy"])
            let legacySearch = try await Self.query(url, key: nil, provider: locked).search(query: "alpha")
            #expect(legacySearch.results.map(\.id) == ["legacy"])
            #expect(legacySearch.outcome.warnings?.contains { $0.contains("schema 3") } == true)
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "3")

            let scopedUpgrade = await #expect(throws: SmithError.self) {
                try await Self.sync([event], at: url)
            }
            #expect(scopedUpgrade?.code == "search_index_schema_mismatch")
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "3")

            _ = try await Self.service([event], at: url, key: Self.keyA).sync(requestedDomains: nil)
            #expect(try SemanticIndexDatabase.readMetaValue("schema_version", at: url) == "4")
            #expect(try SemanticIndexDatabase.readMetaValue("lexical_key_check", at: url) == Self.keyA.check)
            #expect(try Self.matches("alpha", at: url).count == 1)

            let lockedAgain = await #expect(throws: SmithError.self) {
                _ = try await Self.service([], at: url, key: nil, provider: locked).sync(requestedDomains: [.calendar])
            }
            #expect(lockedAgain?.code == "search_index_key_locked")
            #expect(try Self.matches("alpha", at: url).count == 1)
            let page = try await Self.query(url, key: nil, provider: locked).search(query: "alpha")
            #expect(page.results.map(\.id) == ["event-1"])
            #expect(page.outcome.warnings?.contains { $0.contains("Keychain") } == true)
        }
    }

    @Test("A replaced or missing key disables exact words on reads and fails sync until a rebuild")
    func mismatchedKeyNeedsRebuild() async throws {
        try await Self.withIndex { url in
            try await Self.sync(Self.rankingDocuments, at: url)
            let mismatch = await #expect(throws: SmithError.self) {
                _ = try await Self.service(Self.rankingDocuments, at: url, key: Self.keyB)
                    .sync(requestedDomains: [.calendar])
            }
            #expect(mismatch?.code == "search_index_key_mismatch")
            #expect(mismatch?.payload.remediation?.contains("rebuild") == true)

            for provider in [{ _ in Self.keyB }, { _ in nil }] as [SemanticLexicalKey.Provider] {
                let page = try await Self.query(url, key: nil, provider: provider).search(
                    query: "invoice 4471", requestedDomains: [.calendar]
                )
                #expect(page.results.map(\.id) == ["event-a", "event-b", "event-c"])
                #expect(page.outcome.warnings?.contains { $0.contains("rebuild") } == true)
            }

            _ = try await Self.service(Self.rankingDocuments, at: url, key: Self.keyB).sync(rebuildFirst: true)
            #expect(try SemanticIndexDatabase.readMetaValue("lexical_key_check", at: url) == Self.keyB.check)
            let rebuilt = try await Self.query(url, key: Self.keyB).search(
                query: "invoice 4471", requestedDomains: [.calendar]
            )
            #expect(rebuilt.results.first?.id == "event-b")
            #expect(rebuilt.outcome.warnings == nil)
        }
    }

    @Test("Step B scoped and unscoped vector scans use their index order with no temp B-tree")
    func vectorScansAvoidTempSorts() throws {
        try Self.withIndexSync { url in
            _ = try SemanticIndexDatabase(url: url)
            let scoped = SemanticIndexVectorScan(
                slices: [
                    SemanticIndexScopeSlice(domain: .memos, accounts: ["work"]),
                    SemanticIndexScopeSlice(domain: .calendar)
                ],
                space: "space", since: 10, before: 20
            )
            let unscoped = SemanticIndexVectorScan(slices: nil, space: "space", since: 10, before: nil)
            let plans = try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
                try (scoped.statements() + unscoped.statements()).map { statement in
                    try connection.query("EXPLAIN QUERY PLAN " + statement.sql, bindings: statement.bindings) {
                        $0.string(at: 3) ?? ""
                    }.joined(separator: "\n")
                }
            }
            #expect(plans.count == 3)
            #expect(plans.allSatisfy { !$0.contains("TEMP B-TREE") })
            #expect(plans.prefix(2).allSatisfy { $0.contains("idx_index_items_domain_account") })
            #expect(plans.last?.contains("SCAN i") == true)
            #expect(plans.allSatisfy { $0.contains("sqlite_autoindex_index_vectors_1") })
        }
    }

    @Test("Fusion keeps dated Conversation slices apart and folds multi-slice records to their best fused slice")
    func fusionKeepsMessagesSlicesAndDeduplicatesRecords() {
        func slice(_ key: String, _ domain: SearchDomainKind, _ source: String, _ score: Double, _ lexical: Bool)
            -> SemanticRankedSlice {
            SemanticRankedSlice(
                candidate: SemanticHydrationCandidate(
                    itemKey: key, domain: domain, accountScope: "default", sourceID: source, score: score
                ),
                lexicalMatch: lexical
            )
        }
        let slices = [
            slice("messages:default:chat#s-1", .messages, "chat", 0.9, false),
            slice("messages:default:chat#s-2", .messages, "chat", 0.8, true),
            slice("memos:default:m1", .memos, "m1", 0.7, false),
            slice("memos:default:m1#1", .memos, "m1", 0.6, true),
            slice("calendar:default:e1", .calendar, "e1", 0.5, false)
        ]
        let fused = SemanticRankFusion.fuse(slices)
        #expect(fused.map(\.itemKey) == [
            "messages:default:chat#s-2", "memos:default:m1#1", "messages:default:chat#s-1", "calendar:default:e1"
        ])
        #expect(fused.map(\.score) == [0.8, 0.6, 0.9, 0.5])

        let denseOnly = SemanticRankFusion.fuse(slices.map {
            SemanticRankedSlice(candidate: $0.candidate, lexicalMatch: false)
        })
        #expect(denseOnly.map(\.itemKey) == [
            "messages:default:chat#s-1", "messages:default:chat#s-2", "memos:default:m1", "calendar:default:e1"
        ])
    }
}

extension SemanticIndexLexicalFTS5Tests {
    @Test("No indexed word reaches semantic-index.sqlite, its WAL, or its shared memory")
    func noPlaintextWordsOnDisk() async throws {
        try await Self.withIndex { url in
            let secret = SemanticSourceDocument(
                domain: .calendar, sourceID: "event-1", updatedAt: 1,
                title: "Zanzibarcanary", text: "quixoticmarker velvetpassphrase"
            )
            try await Self.sync([secret], at: url)
            #expect(try Self.matches("quixoticmarker", at: url).count == 1)
            var bytes = Data()
            for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
                bytes.append(try Data(contentsOf: URL(fileURLWithPath: url.path + suffix)))
            }
            for word in ["zanzibarcanary", "Zanzibarcanary", "quixoticmarker", "velvetpassphrase"] {
                #expect(bytes.range(of: Data(word.utf8)) == nil, "Leaked \(word)")
            }
        }
    }
}

extension SemanticIndexLexicalFTS5Tests {
    /// Query axis 0: `event-a` scores 1.0, `event-b` 0.6 (and holds the exact words), `event-c` 0.
    static let rankingDocuments = [
        SemanticSourceDocument(
            domain: .calendar, sourceID: "event-a", updatedAt: 1, title: "Weekly sync", text: "Discuss the roadmap"
        ),
        SemanticSourceDocument(
            domain: .calendar, sourceID: "event-b", updatedAt: 1, title: "Dentist", text: "Invoice 4471 for cleaning"
        ),
        SemanticSourceDocument(domain: .calendar, sourceID: "event-c", updatedAt: 1, text: "Lunch with the team")
    ]

    static func vector(for text: String) -> [Float] {
        var vector = [Float](repeating: 0, count: SemanticVectorSpace.dimension)
        if text.contains("roadmap") || text.contains("alpha") {
            vector[0] = 1
        } else if text.contains("Invoice") {
            vector[0] = 0.6
            vector[1] = 0.8
        } else {
            vector[1] = 1
        }
        return vector
    }

    static func embed(_ texts: [String]) async throws -> EmbeddedTextBatch {
        EmbeddedTextBatch(modelID: model, vectors: texts.map(vector(for:)), promptTokens: texts.count)
    }

    static func service(
        _ documents: [SemanticSourceDocument], at url: URL, key: SemanticLexicalKey?,
        provider: SemanticLexicalKey.Provider? = nil
    ) -> SemanticIndexSyncService {
        let lexicalKey: SemanticLexicalKey.Provider? = provider ?? key.map { key in { @Sendable _ in key } }
        return SemanticIndexSyncService(
            databaseURL: url,
            fetchDocuments: { domain in documents.filter { $0.domain == domain } },
            embedTexts: embed,
            lexicalKey: lexicalKey
        )
    }

    static func sync(
        _ documents: [SemanticSourceDocument], at url: URL, domains: [SearchDomainKind] = [.calendar]
    ) async throws {
        _ = try await service(documents, at: url, key: keyA).sync(requestedDomains: domains)
    }

    static func query(
        _ url: URL, key: SemanticLexicalKey?, provider: SemanticLexicalKey.Provider? = nil, observed: SQLLog? = nil
    ) -> SemanticIndexQueryService {
        let lexicalKey: SemanticLexicalKey.Provider? = provider ?? key.map { key in { @Sendable _ in key } }
        var observer: SemanticIndexQueryService.SQLObserver?
        if let observed { observer = { sql, _ in observed.append(sql) } }
        return SemanticIndexQueryService(
            databaseURL: url,
            embedQuery: { _ in
                var vector = [Float](repeating: 0, count: SemanticVectorSpace.dimension)
                vector[0] = 1
                return EmbeddedTextBatch(modelID: model, vectors: [vector], promptTokens: 1)
            },
            hydrate: { .found(.object(["id": .string($0.sourceID)])) },
            lexicalKey: lexicalKey,
            sqlObserver: observer
        )
    }

    static func ingestMedia(sourceID: String, at url: URL) async throws {
        let candidate = SemanticMediaCandidate(
            domain: .photos, sourceID: sourceID, updatedAt: 1, modality: .image, fingerprint: "\(sourceID):1"
        )
        _ = try await MediaIngestionService(
            databaseURL: url,
            stageBatch: { batch, directory in
                batch.map { StagedSemanticMedia(candidate: $0, stagedFileURL: directory.appendingPathComponent("x")) }
            },
            embedMediaBatch: { _, files in
                EmbeddedTextBatch(modelID: model, vectors: files.map { _ in vector(for: "") }, promptTokens: 1)
            }
        ).ingest(candidates: [candidate])
    }

    /// The index rows whose postings contain every word of `words` under `keyA`.
    static func matches(_ words: String, at url: URL) throws -> [Int64] {
        let tokens = keyA.tokens(in: words).joined(separator: " ")
        return try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
            try connection.query(
                "SELECT rowid FROM index_lexical_fts WHERE index_lexical_fts MATCH ?", bindings: [.text(tokens)]
            ) { $0.int64(at: 0) ?? -1 }
        }
    }

    static func lexicalRowIDs(at url: URL) throws -> [Int64] {
        try SmithSQLiteDatabase.withSnapshot(at: url.path) { connection in
            try connection.query("SELECT rowid FROM index_lexical_fts") { $0.int64(at: 0) ?? -1 }
        }
    }

    /// A Schema v3 index as earlier builds wrote it, holding one Event slice.
    static func writeV3Index(at url: URL) throws {
        let database = try SmithSQLiteWritableDatabase(path: url.path)
        try database.execute("""
        CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE index_items (
            item_key TEXT PRIMARY KEY, domain TEXT NOT NULL, account_scope TEXT NOT NULL,
            source_id TEXT NOT NULL, chunk_id TEXT NOT NULL DEFAULT '', span_start INTEGER, span_end INTEGER,
            updated_at INTEGER NOT NULL, content_hash BLOB NOT NULL, media_hash BLOB,
            text_complete INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE index_vectors (
            item_key TEXT NOT NULL REFERENCES index_items(item_key) ON DELETE CASCADE,
            vector_space_id TEXT NOT NULL, modality TEXT NOT NULL DEFAULT 'text', vec_768 BLOB NOT NULL,
            PRIMARY KEY (item_key, vector_space_id, modality)
        );
        INSERT INTO index_meta VALUES ('schema_version', '3');
        INSERT INTO index_items (item_key, domain, account_scope, source_id, updated_at, content_hash)
            VALUES ('calendar:default:legacy', 'calendar', 'default', 'legacy', 1, x'00');
        """)
        let space = SemanticVectorSpace.id(modelRevision: model)
        try database.run(
            "INSERT INTO index_vectors VALUES ('calendar:default:legacy', ?, 'text', ?)",
            [.text(space), .blob(VectorScorer.encodeFloat32Blob(vector(for: "")))]
        )
    }

    static func withIndex(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cbl-fts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder.appendingPathComponent("semantic-index.sqlite"))
    }

    static func withIndexSync(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cbl-fts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appendingPathComponent("semantic-index.sqlite"))
    }
}

/// The SQL statements a query service ran, in order.
final class SQLLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var statements: [String] { lock.withLock { storage } }
    func append(_ sql: String) { lock.withLock { storage.append(sql) } }
    func reset() { lock.withLock { storage = [] } }
}
