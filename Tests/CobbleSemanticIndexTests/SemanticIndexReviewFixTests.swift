import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite
import Testing
@testable import cobble

@Suite("Semantic Index v2 Schema Upgrade and Empty-Window Pruning")
struct SemanticIndexReviewFixTests {
    @Test("Schema-2 DELETE index upgrades cleanly on sync and rebuild")
    func schemaTwoDeleteIndexUpgradesOnSyncAndRebuild() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("upgrade-v2.sqlite")
        let legacyDB = try SmithSQLiteWritableDatabase(path: indexURL.path)
        try legacyDB.execute("PRAGMA journal_mode = DELETE;")
        try legacyDB.execute("CREATE TABLE index_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);")
        try legacyDB.run("INSERT INTO index_meta (key, value) VALUES ('schema_version', '2')")

        let service = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { domain in
                guard domain == .memos else { return [] }
                return [Self.memoDoc(id: "memo-1", text: "hello"), Self.memoDoc(id: "memo-2", text: "secret")]
            },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )

        let upgraded = try await service.sync(requestedDomains: [.memos])
        #expect(upgraded.domainCounts == ["memos": 2])
        let filteredStatus = try SemanticIndexDatabase.inspectStatus(
            at: indexURL, now: Date(), staleAfterHours: 24,
            scope: [SemanticIndexScopeSlice(domain: .calendar)]
        )
        #expect(filteredStatus.domainCounts.isEmpty)
        #expect(filteredStatus.totalVectors == 0)
        #expect(filteredStatus.syncedAt == nil)
        let rebuilt = try await service.sync(rebuildFirst: true)
        #expect(rebuilt.domainCounts == ["memos": 2])
    }

    @Test("allowPermissionSkip continues past a blocked Calendar slice and reports it in warning")
    func permissionSkipContinuesPastBlockedDomain() async throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("guards.sqlite")
        let service = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { domain in
                if domain == .calendar {
                    throw SmithError(
                        code: "calendar_permission_required", message: "Denied", exitCode: .permissionOrGuardBlocked
                    )
                }
                return SemanticSlicePlan(streamPages: { consume in
                    try await consume([SemanticSourceDocument(
                        domain: domain, sourceID: "id-1", updatedAt: 100, text: "body"
                    )])
                })
            },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        let autoStatus = try await service.sync(requestedDomains: [.calendar, .reminders], allowPermissionSkip: true)
        #expect(autoStatus.domainCounts["reminders"] == 1)
        #expect(autoStatus.domainCounts["calendar"] == nil)
        #expect(autoStatus.warning?.contains("Skipped calendar") == true)

        await #expect(throws: SmithError.self) {
            _ = try await service.sync(requestedDomains: [.calendar], allowPermissionSkip: false)
        }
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
            fetchDocuments: { domain in domain == .messages ? chunks : [] },
            embedTexts: { texts in
                EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        #expect(try await initial.sync(requestedDomains: [.messages]).totalVectors == 2)

        let retracting = SemanticIndexSyncService(
            databaseURL: indexURL,
            planSlice: { _ in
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
            fetchDocuments: { _ in [evtA] },
            embedTexts: { texts in
                await firstStarted.open()
                try await Task.sleep(for: .milliseconds(80))
                return EmbeddedTextBatch(modelID: "model-v3", vectors: texts.map { _ in Self.axis(0) }, promptTokens: 2)
            }
        )
        let secondSync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { _ in [evtA, evtB] },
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
        let plan = try await sources.planSlice(in: .calendar, indexURL: indexURL, rebuildFirst: false)
        #expect(plan.activeSourceIDs?() == nil)
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-revfix-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func memoDoc(id: String, text: String) -> SemanticSourceDocument {
        SemanticSourceDocument(domain: .memos, sourceID: id, updatedAt: 10, text: text)
    }

    private static func axis(_ index: Int) -> [Float] {
        var vec = [Float](repeating: 0, count: SemanticVectorSpace.dimension)
        vec[index] = 1
        return vec
    }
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
