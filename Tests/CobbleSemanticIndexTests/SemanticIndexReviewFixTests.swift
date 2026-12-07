import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing
@testable import cobble

@Suite("Semantic Index v2 Schema Upgrade, Scope Guards, and Empty-Window Pruning")
struct SemanticIndexReviewFixTests {
    @Test("Schema-2 DELETE index upgrades cleanly on owner sync/rebuild and refuses scoped sync reset")
    func schemaTwoDeleteIndexUpgradesOnOwnerSyncAndRefusesScopedReset() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("upgrade-v2.sqlite")
        let legacyDB = try SmithSQLiteWritableDatabase(path: indexURL.path)
        try legacyDB.execute("PRAGMA journal_mode = DELETE;")
        try legacyDB.execute("CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        try legacyDB.run("INSERT INTO index_meta (key, value) VALUES ('schema_version', '2')")

        let rawToken = ScopeToken.generate()
        let entry = ScopeEntry(
            tokenSha256: ScopeToken.sha256Hex(rawToken),
            createdAt: "2026-12-07T12:00:00Z",
            domains: ["mail": ScopeDomainRule(level: "r", accounts: ["work"])]
        )
        let scopeDoc = ScopeFileDocument(scopes: ["mail-only": entry])
        let registry = DomainRegistry(descriptors: [
            DomainDescriptor(id: "mail", capabilityLevels: ["r"], requiresScopedAccounts: true)
        ])
        let service = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, account in
                guard domain == .mail else { return [] }
                return [
                    Self.mailDoc(account: account ?? "work", id: "m-1", text: "hello"),
                    Self.mailDoc(account: "other", id: "m-2", text: "secret")
                ]
            },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        let scopedErr = await #expect(throws: SmithError.self) {
            _ = try await service.sync(
                requestedDomains: [.mail], scopeToken: rawToken, scopeDocument: scopeDoc, registry: registry
            )
        }
        #expect(scopedErr?.code == "search_index_schema_mismatch")

        let upgraded = try await service.sync(requestedDomains: [.mail])
        #expect(upgraded.domainCounts == ["mail": 2])
        let scopedStatus = try SemanticIndexDatabase.inspectStatus(
            at: indexURL, now: Date(), staleAfterHours: 24,
            scope: [SemanticIndexScopeSlice(domain: .mail, accounts: ["work"])]
        )
        #expect(scopedStatus.domainCounts == ["mail": 1])
        #expect(scopedStatus.totalVectors == 1)
        #expect(scopedStatus.syncedAt == nil)
        let rebuilt = try await service.sync(rebuildFirst: true)
        #expect(rebuilt.domainCounts == ["mail": 2])
    }

    @Test("Mail account filter skips Messages cursor and allowPermissionSkip continues past blocked domains")
    func accountFilterAndPermissionSkipContinue() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("guards.sqlite")
        let messagesCalled = SyncFlag()
        let service = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { domain, _ in
                if domain == .messages {
                    messagesCalled.set()
                    return SemanticSlicePlan(
                        streamPages: { _ in },
                        commitMetadata: { ["cursor:messages": "2026-12-07T00:00:00Z"] }
                    )
                }
                if domain == .contacts {
                    throw SmithError(
                        code: "contacts_permission_required", message: "Denied", exitCode: .permissionOrGuardBlocked
                    )
                }
                return SemanticSlicePlan(streamPages: { consume in
                    try await consume([SemanticSourceDocument(
                        domain: domain, accountScope: domain == .mail ? "work" : "default",
                        sourceID: "id-1", updatedAt: 100, text: "body"
                    )])
                })
            },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        _ = try await service.sync(requestedAccount: "work")
        #expect(!messagesCalled.value())
        #expect(try SemanticIndexDatabase.readMetaValue("cursor:messages", at: indexURL) == nil)

        let autoStatus = try await service.sync(requestedDomains: [.contacts, .reminders], allowPermissionSkip: true)
        #expect(autoStatus.domainCounts["reminders"] == 1)
        #expect(autoStatus.warning?.contains("Skipped contacts") == true)
    }

    @Test("Empty retracted Messages replacement window removes only slices at or after windowStart")
    func emptyMessagesWindowRemovesRetractedSlices() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("retract.sqlite")
        let chunks = SemanticDocumentChunker.chunkConversation(sourceID: "chat-42", title: "Example", messages: [
            SemanticMessageLine(speaker: "A", text: "Earlier topic", timestamp: 1_710_000_000),
            SemanticMessageLine(speaker: "B", text: "Later retracted topic", timestamp: 1_720_000_000)
        ])
        let initial = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain, _ in domain == .messages ? chunks : [] },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        #expect(try await initial.sync(requestedDomains: [.messages]).totalVectors == 2)

        let retracting = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { _, _ in
                SemanticSlicePlan(
                    streamPages: { _ in },
                    replaceWindowStart: { _ in 1_715_000_000 },
                    emptyWindowSourceIDs: { ["chat-42"] }
                )
            },
            embedTexts: { _ in EmbeddedTextBatch(modelID: "model-v3", vectors: [], promptTokens: 0) }
        )
        let afterRetract = try await retracting.sync(requestedDomains: [.messages])
        #expect(afterRetract.domainCounts == ["messages": 1])
        #expect(afterRetract.totalVectors == 1)
    }

    @Test("Overlapping syncs serialize via lock so an older snapshot never prunes a newer Event")
    func overlappingSyncsSerializeAndPreserveNewerItems() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("concurrent.sqlite")
        let evtA = SemanticSourceDocument(domain: .calendar, sourceID: "evt-a", updatedAt: 10, text: "First event")
        let evtB = SemanticSourceDocument(domain: .calendar, sourceID: "evt-b", updatedAt: 20, text: "Second event")
        let firstStarted = AsyncGate()
        let firstSync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { _, _ in [evtA] },
            embedTexts: { texts in
                await firstStarted.open()
                try await Task.sleep(for: .milliseconds(80))
                return EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        let secondSync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { _, _ in [evtA, evtB] },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(1) }, promptTokens: 2)
            }
        )
        let taskOne = Task { try await firstSync.sync(requestedDomains: [.calendar]) }
        await firstStarted.wait()
        let taskTwo = Task { try await secondSync.sync(requestedDomains: [.calendar]) }
        _ = try await taskOne.value
        let finalStatus = try await taskTwo.value
        #expect(finalStatus.domainCounts == ["calendar": 2])
        #expect(finalStatus.totalVectors == 2)
    }

    @Test("Partial Calendar read with calendarsSkipped array decodes cleanly and preserves existing vectors")
    func partialCalendarReadWithSkippedArrayPreservesVectors() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("cal-partial.sqlite")
        let payload = """
        {"results":[{"id":"evt-1","title":"Checkup","startDate":"2026-12-07T10:00:00Z"}],\
        "calendarsSkipped":[{"title":"Private","reason":"unavailable"}]}
        """
        let sources = SearchHostSources { _ in
            PermissionHostOneShotResult(exitCode: 0, stdout: Data(payload.utf8))
        }
        let plan = try await sources.planSlice(in: .calendar, account: nil, indexURL: indexURL, rebuildFirst: false)
        #expect(plan.activeSourceIDs?() == nil)
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-revfix-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func mailDoc(account: String, id: String, text: String) -> SemanticSourceDocument {
        SemanticSourceDocument(domain: .mail, accountScope: account, sourceID: id, updatedAt: 10, text: text)
    }

    private static func axis(_ index: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: SemanticVectorSpace.dimension)
        vec[index] = 1
        return vec
    }
}

private final class SyncFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.withLock { flag = true } }
    func value() -> Bool { lock.withLock { flag } }
}

private actor AsyncGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}
