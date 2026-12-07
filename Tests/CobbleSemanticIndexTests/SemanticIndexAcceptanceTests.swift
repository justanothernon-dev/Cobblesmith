import CobbleSemanticIndex
import Darwin
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import SmithTestSupport
import Testing

@Suite("Privacy-Preserving Cross-Domain Semantic Index Acceptance")
struct SemanticIndexAcceptanceTests {
    @Test("S-09: zero plaintext stored on disk, 0600 backup-excluded file, and 7-domain default sync")
    func zeroPlaintextPermissionsAndDefaultSyncDomains() async throws {
        let fixture = try Self.makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixture.dir) }

        let syncedDomains = LockedBox<[SearchDomainKind]>([])
        let syncService = Self.makeCanarySyncService(indexURL: fixture.indexURL, syncedDomains: syncedDomains)
        let status = try await syncService.sync(now: fixture.syncTime)
        #expect(status.present)
        #expect(status.totalVectors == SearchDomainKind.allCases.count)
        #expect(Set(syncedDomains.snapshot()) == Set(SearchDomainKind.allCases))

        var statInfo = stat()
        #expect(stat(fixture.indexURL.path, &statInfo) == 0)
        #expect((statInfo.st_mode & 0o777) == 0o600)
        let resourceValues = try fixture.indexURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(resourceValues.isExcludedFromBackup == true)

        let rawDiskBytes = try Self.allSQLiteBytes(around: fixture.indexURL)
        for canary in Self.canaryMarkers {
            #expect(rawDiskBytes.range(of: Data(canary.utf8)) == nil, "Leaked canary \(canary) in SQLite bytes")
        }
    }

    @Test("S-09: Mail-only Scope Token binds domain IN ('mail') in SQL and blocks ungranted domains")
    func mailOnlyScopeTokenEnforcesSQLDomainFilter() async throws {
        let fixture = try Self.makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixture.dir) }

        let syncService = Self.makeCanarySyncService(indexURL: fixture.indexURL, syncedDomains: LockedBox([]))
        _ = try await syncService.sync(now: fixture.syncTime)

        let rawToken = ScopeToken.generate()
        let scopeDoc = ScopeFileDocument(scopes: [
            "mail-only": ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(rawToken),
                createdAt: "2026-12-07T12:00:00Z",
                domains: ["mail": ScopeDomainRule(level: "r", accounts: ["work"])]
            )
        ])
        let observedQueries = LockedBox<[(String, [SmithSQLiteValue])]>([])
        let queryService = Self.makeQueryService(
            indexURL: fixture.indexURL,
            modelID: "embeddinggemma-2-coreml-rev1",
            deletedIDs: [],
            observedQueries: observedQueries
        )

        let page = try await queryService.search(
            query: "quarterly invoice",
            scopeToken: rawToken,
            scopeDocument: scopeDoc,
            registry: Self.testRegistry,
            now: fixture.syncTime
        )
        #expect(page.results.map(\.domain) == ["mail"])
        #expect(page.results.map(\.id) == ["msg-101"])

        let vectorSelects = observedQueries.snapshot().filter { $0.0.localizedCaseInsensitiveContains("index_items") }
        #expect(!vectorSelects.isEmpty)
        let boundStrings = vectorSelects.flatMap(\.1).compactMap { value -> String? in
            if case let .text(str) = value { return str }
            return nil
        }
        #expect(boundStrings.contains("mail"))
        #expect(!boundStrings.contains("messages"))
        #expect(!boundStrings.contains("memos"))

        await #expect(throws: SmithError.self) {
            _ = try await queryService.search(
                query: "dinner plan",
                requestedDomains: [.messages],
                scopeToken: rawToken,
                scopeDocument: scopeDoc,
                registry: Self.testRegistry,
                now: fixture.syncTime
            )
        }
    }

    @Test("S-10: guards vector_space_id mismatch, tombstones deleted items on hydration, and flags 24h staleness")
    func guardsVectorSpaceTombstonesDeletedAndFlagsStaleness() async throws {
        let fixture = try Self.makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: fixture.dir) }

        let emptyQuery = Self.makeQueryService(
            indexURL: fixture.indexURL,
            modelID: "embeddinggemma-2-coreml-rev1",
            deletedIDs: [],
            observedQueries: LockedBox([])
        )
        let notReadyErr = await #expect(throws: SmithError.self) {
            _ = try await emptyQuery.search(query: "invoice", registry: Self.testRegistry, now: fixture.syncTime)
        }
        #expect(notReadyErr?.payload.code == "search_index_not_ready")
        #expect(notReadyErr?.payload.retrySafe == true)

        let syncService = Self.makeCanarySyncService(indexURL: fixture.indexURL, syncedDomains: LockedBox([]))
        _ = try await syncService.sync(now: fixture.syncTime)

        let mismatchedQuery = Self.makeQueryService(
            indexURL: fixture.indexURL,
            modelID: "embeddinggemma-2-coreml-rev2",
            deletedIDs: [],
            observedQueries: LockedBox([])
        )
        let mismatchErr = await #expect(throws: SmithError.self) {
            _ = try await mismatchedQuery.search(query: "invoice", registry: Self.testRegistry, now: fixture.syncTime)
        }
        #expect(mismatchErr?.payload.code == "search_index_vector_space_mismatch")

        let staleTime = fixture.syncTime.addingTimeInterval(26 * 3_600)
        let deletingQuery = Self.makeQueryService(
            indexURL: fixture.indexURL,
            modelID: "embeddinggemma-2-coreml-rev1",
            deletedIDs: ["msg-101"],
            observedQueries: LockedBox([])
        )
        let hydratedPage = try await deletingQuery.search(
            query: "invoice",
            requestedDomains: [.mail, .messages],
            registry: Self.testRegistry,
            now: staleTime
        )
        #expect(!hydratedPage.results.map(\.id).contains("msg-101"))
        #expect(hydratedPage.outcome.warnings?.isEmpty == false)

        let database = try SemanticIndexDatabase(url: fixture.indexURL)
        #expect(try database.itemCount(domain: .mail) == 0)
        let staleStatus = try SemanticIndexDatabase.inspectStatus(at: fixture.indexURL, now: staleTime)
        #expect(staleStatus.stale)
        #expect(staleStatus.warning != nil)
    }

    @Test("S-10 & S-11: search schemas validate and domain search commands reject --semantic and --vector")
    func searchSchemasValidateAndDomainCommandsStayFreeOfSemanticFlags() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let targets = [
            ["search"], ["search", "index", "status"], ["search", "index", "sync"], ["search", "index", "rebuild"]
        ]
        for target in targets {
            let schemaRun = try await TestProcess.run(
                executable: cobbleBinary,
                arguments: ["schema"] + target,
                standardInput: .nullDevice
            )
            #expect(schemaRun.exitCode == 0, "Expected schema for \(target) to succeed")
        }

        let statusSample = SearchIndexStatus(
            present: true,
            path: "/tmp/semantic-index.sqlite",
            vectorSpaceId: SemanticVectorSpace.id(modelRevision: "embeddinggemma-2-coreml-rev1"),
            syncedAt: "2026-12-07T12:00:00Z",
            domainCounts: ["mail": 2, "messages": 1],
            totalVectors: 3,
            stale: false
        )
        let renderedStatus = try #require(
            String(data: try SmithRenderer.renderSingleton(statusSample).stdout, encoding: .utf8)
        )
        let statusViolations = try await JSONSchemaChecker.violations(
            response: renderedStatus,
            command: ["search", "index", "status"]
        )
        #expect(statusViolations.isEmpty, "Status schema violations: \(statusViolations)")

        for rejectedArgs in [
            ["mail", "search", "--semantic", "invoice"],
            ["mail", "search", "--vector", "invoice"],
            ["messages", "search", "--semantic", "dinner"],
            ["photos", "query", "--semantic"],
            ["photos", "query", "--vector"]
        ] {
            let run = try await TestProcess.run(
                executable: cobbleBinary,
                arguments: rejectedArgs,
                standardInput: .nullDevice
            )
            #expect(run.exitCode != 0, "Expected \(rejectedArgs) to be rejected")
        }
    }
}

extension SemanticIndexAcceptanceTests {
    fileprivate static let canaryMarkers = [
        "CANARY-MAIL-ALPHA-8472910-SECRET-RECEIPT",
        "CANARY-MSG-BRAVO-5920184-PRIVATE-TURN",
        "CANARY-MEMO-CHARLIE-3104829-VOICE-TRANSCRIPT",
        "CANARY-PHOTO-DELTA-7619203-SCENE-CAPTION",
        "CANARY-CALENDAR-ECHO-9102834-AGENDA-NOTES",
        "CANARY-REMINDER-FOXTROT-4510928-TASK-NOTES",
        "CANARY-CONTACT-GOLF-6728190-CARD-NOTES"
    ]

    fileprivate static var testRegistry: DomainRegistry {
        DomainRegistry(descriptors: [
            DomainDescriptor(id: "mail", requiresScopedAccounts: true),
            DomainDescriptor(id: "messages"),
            DomainDescriptor(id: "memos"),
            DomainDescriptor(id: "photos"),
            DomainDescriptor(id: "calendar"),
            DomainDescriptor(id: "reminders"),
            DomainDescriptor(id: "contacts")
        ])
    }

    fileprivate struct FixturePaths {
        let dir: URL
        let indexURL: URL
        let syncTime: Date
    }

    fileprivate static func makeFixtureDirectory() throws -> FixturePaths {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s09-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return FixturePaths(
            dir: dir,
            indexURL: dir.appendingPathComponent("state/semantic-index.sqlite"),
            syncTime: Date(timeIntervalSince1970: 1_796_644_800)
        )
    }

    fileprivate static func allSQLiteBytes(around indexURL: URL) throws -> Data {
        var combined = Data()
        for suffix in ["", "-wal", "-shm"] {
            let candidate = URL(fileURLWithPath: indexURL.path + suffix)
            if FileManager.default.fileExists(atPath: candidate.path) {
                combined.append(try Data(contentsOf: candidate))
            }
        }
        return combined
    }

    fileprivate static func basisVector(slot: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: 768)
        vec[slot] = 1.0
        return vec
    }

    fileprivate static func makeCanarySyncService(
        indexURL: URL,
        syncedDomains: LockedBox<[SearchDomainKind]>
    ) -> SemanticIndexSyncService {
        SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, _ in
                syncedDomains.withValue { $0.append(domain) }
                return Self.fixtureDocuments(for: domain)
            },
            embedTexts: { texts in
                let vectors = texts.map { text -> [Float] in
                    if text.contains("Quarterly Invoice") { return Self.basisVector(slot: 0) }
                    if text.contains("Alex Rivera") { return Self.basisVector(slot: 1) }
                    return Self.basisVector(slot: 2)
                }
                return EmbeddedTextBatch(
                    modelID: "embeddinggemma-2-coreml-rev1",
                    vectors: vectors,
                    promptTokens: texts.count * 8
                )
            }
        )
    }

    private static func fixtureDocuments(for domain: SearchDomainKind) -> [SemanticSourceDocument] {
        switch domain {
        case .mail:
            return [SemanticSourceDocument(
                domain: .mail, accountScope: "work", sourceID: "msg-101",
                updatedAt: 1_796_640_000, title: "Quarterly Invoice", text: Self.canaryMarkers[0]
            )]
        case .messages:
            return [SemanticSourceDocument(
                domain: .messages, sourceID: "chat-202",
                updatedAt: 1_796_640_100, title: "Alex Rivera", text: Self.canaryMarkers[1]
            )]
        case .memos:
            return [SemanticSourceDocument(
                domain: .memos, sourceID: "memo-303",
                updatedAt: 1_796_640_200, title: "Sprint Recap", text: Self.canaryMarkers[2]
            )]
        case .photos:
            return [SemanticSourceDocument(
                domain: .photos, sourceID: "asset-404",
                updatedAt: 1_796_640_300, title: "Receipt Photo", text: Self.canaryMarkers[3]
            )]
        case .calendar:
            return [SemanticSourceDocument(
                domain: .calendar, sourceID: "event-505",
                updatedAt: 1_796_640_400, title: "Roof Inspection", text: Self.canaryMarkers[4]
            )]
        case .reminders:
            return [SemanticSourceDocument(
                domain: .reminders, sourceID: "rem-606",
                updatedAt: 1_796_640_500, title: "Buy Adapter", text: Self.canaryMarkers[5]
            )]
        case .contacts:
            return [SemanticSourceDocument(
                domain: .contacts, sourceID: "card-707",
                updatedAt: 1_796_640_600, title: "Jordan Chen", text: Self.canaryMarkers[6]
            )]
        }
    }

    fileprivate static func makeQueryService(
        indexURL: URL,
        modelID: String,
        deletedIDs: Set<String>,
        observedQueries: LockedBox<[(String, [SmithSQLiteValue])]>
    ) -> SemanticIndexQueryService {
        SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in
                EmbeddedTextBatch(
                    modelID: modelID,
                    vectors: [[0.9, 0.4, 0.1] + [Float](repeating: 0, count: 765)],
                    promptTokens: 5
                )
            },
            hydrate: { candidate in
                if deletedIDs.contains(candidate.sourceID) {
                    return .notFound
                }
                return .found(.object([
                    "id": .string(candidate.sourceID),
                    "summary": .string("hydrated-\(candidate.domain.rawValue)")
                ]))
            },
            sqlObserver: { sql, bindings in
                observedQueries.withValue { $0.append((sql, bindings)) }
            }
        )
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }

    func snapshot() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
