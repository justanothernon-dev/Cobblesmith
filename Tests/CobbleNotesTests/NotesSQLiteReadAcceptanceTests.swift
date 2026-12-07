import CobbleNotes
import CoreGraphics
import Foundation
import SmithCore
import SmithTestSupport
import SmithVision
import Testing

@Suite("CobbleNotes Slice 2 Single-Snapshot SQLite Read Engine Acceptance")
struct NotesSQLiteReadAcceptanceTests {
    static let workAcctUUID = "A1000000-0000-4000-8000-000000000001"
    static let personalAcctUUID = "A2000000-0000-4000-8000-000000000002"
    static let workFolderUUID = "F1000000-0000-4000-8000-000000000001"
    static let smartFolderUUID = "F2000000-0000-4000-8000-000000000002"
    static let personalFolderUUID = "F3000000-0000-4000-8000-000000000003"
    static let richNoteUUID = "B1000000-0000-4000-8000-000000000001"
    static let targetNoteUUID = "B2000000-0000-4000-8000-000000000002"
    static let lockedNoteUUID = "B3000000-0000-4000-8000-000000000003"
    static let personalNoteUUID = "B4000000-0000-4000-8000-000000000004"
    static let tableAttUUID = "C1000000-0000-4000-8000-000000000001"
    static let audioAttUUID = "C2000000-0000-4000-8000-000000000002"
    static let scanAttUUID = "C3000000-0000-4000-8000-000000000003"
    static let offloadedAttUUID = "C4000000-0000-4000-8000-000000000004"
    static let mediaScanUUID = "D1000000-0000-4000-8000-000000000001"

    @Test("S-03: --direct fails direct_not_allowed (exit 4) and insufficient Scope Token fails scope_denied (exit 4)")
    func directRefusalAndScopeCapabilityEnforcement() async throws {
        let home = try makeTempDir(prefix: "nh")
        defer { try? FileManager.default.removeItem(at: home) }
        let binary = try await TestCLI.buildIfMissing()

        let directOut = try await TestCLI.runIsolated(binary, ["notes", "list", "--direct"], home: home.path)
        #expect(directOut.exitCode == 4)
        #expect(directOut.stdout.contains(#""direct_not_allowed""#))

        let rawToken = ScopeToken.generate()
        let scopesURL = ScopeStore.defaultURL(environment: ["HOME": home.path])
        try ScopeStore(url: scopesURL).mutate { document in
            document.scopes["contacts-only"] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(rawToken),
                createdAt: "2026-12-07T00:00:00Z",
                domains: ["contacts": ScopeDomainRule(level: "r")]
            )
        }

        var hostEnv = ProcessInfo.processInfo.environment
        hostEnv.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        hostEnv.removeValue(forKey: "COBBLE_APP_BUNDLE")
        hostEnv.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        let host = try await TestPermissionHost.start(executable: binary, home: home, environment: hostEnv)
        defer { host.stop() }
        let denied = try await host.run(["notes", "list"], scopeToken: rawToken)
        #expect(denied.exitCode == 4)
        #expect(denied.stdout.contains(#""scope_denied""#))
    }

    @Test("S-04: Account-scoped token enforces alias/UUID equivalence and returns not_found for out-of-scope IDs")
    func accountScopeIsolationAndOracleFreeNotFound() throws {
        let dir = try makeTempDir(prefix: "notes-acct-scope")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture // Keep WAL open during snapshot reads.

        let config = try loadNotesConfig(in: dir)
        let scopedRule = ScopeDomainRule(level: "r", accounts: ["work"])
        let service = makeService(storeRoot: dir, config: config, scopeRule: scopedRule)

        let accts = try service.accounts().results
        #expect(accts.map(\.account) == ["work"])
        #expect(accts.first?.accountId == Self.workAcctUUID)

        let folders = try service.folders().results
        #expect(folders.allSatisfy { $0.account == "work" })
        #expect(folders.contains { $0.id == Self.smartFolderUUID && $0.kind == "smart" })

        let byAlias = try service.list(NotesListQuery(account: "work")).results
        let byUUID = try service.list(NotesListQuery(account: Self.workAcctUUID)).results
        #expect(byAlias.map(\.id) == byUUID.map(\.id))
        #expect(!byAlias.map(\.id).contains(Self.personalNoteUUID))

        assertSmithError("scope_denied", exit: .permissionOrGuardBlocked) {
            _ = try service.list(NotesListQuery(account: "personal"))
        }
        assertSmithError("not_found", exit: .notFound) {
            _ = try service.get(id: Self.personalNoteUUID)
        }
    }

    @Test("S-05: Passive FDA preflight, guarded clean-shutdown immutable=1 reads, and non-empty WAL refusal")
    func passiveFdaAndCleanShutdownWalGuards() throws {
        let dir = try makeTempDir(prefix: "notes-wal-guard")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)

        let deniedEnv = makeFixtureEnv(fda: .denied)
        let deniedSvc = NotesService(NotesServiceConfiguration(storeRootURL: dir, environment: deniedEnv))
        assertSmithError("full_disk_access_required", exit: .permissionOrGuardBlocked) {
            _ = try deniedSvc.list()
        }

        // Clean shutdown: checkpoint & close SQLite so -shm is removed and -wal is 0 bytes.
        fixture.closeCleanlyCheckpointingWAL()
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("NoteStore.sqlite-shm"))
        let cleanSvc = makeService(storeRoot: dir, isNotesRunning: false)
        let cleanRows = try cleanSvc.list().results
        #expect(!cleanRows.isEmpty)

        // Uncheckpointed non-empty -wal without -shm must fail closed (`notes_store_not_ready`, exit 5, retrySafe).
        try Data(repeating: 0x42, count: 512).write(to: dir.appendingPathComponent("NoteStore.sqlite-wal"))
        do {
            _ = try cleanSvc.list()
            Issue.record("Expected notes_store_not_ready")
        } catch let error as SmithError {
            #expect(error.code == "notes_store_not_ready")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == true)
        }
    }

    @Test("S-06 & S-07: Uncheckpointed WAL visibility, Z_OPT revision bump, keyset pagination, and Locked Note guard")
    func liveWalVisibilityKeysetPaginationAndLockedNoteGuard() throws {
        let dir = try makeTempDir(prefix: "notes-wal-live")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        let service = makeService(storeRoot: dir, config: try loadNotesConfig(in: dir))

        let page1 = try service.list(NotesListQuery(account: "work", limit: 2))
        #expect(page1.results.count == 2)
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try service.list(NotesListQuery(account: "work", limit: 2, cursor: cursor))
        #expect(!page2.results.isEmpty)
        #expect(Set(page1.results.map(\.id)).isDisjoint(with: Set(page2.results.map(\.id))))

        let allWork = page1.results + page2.results
        let lockedItem = try #require(allWork.first { $0.id == Self.lockedNoteUUID })
        #expect(lockedItem.locked == true)
        #expect(lockedItem.snippet == nil)
        assertSmithError("note_locked", exit: .permissionOrGuardBlocked) {
            _ = try service.get(id: Self.lockedNoteUUID)
        }

        let beforeRev = try #require(allWork.first { $0.id == Self.targetNoteUUID }).revision
        try fixture.exec(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1 WHERE ZIDENTIFIER = '\(Self.targetNoteUUID)';"
        )
        let afterRev = try service.get(id: Self.targetNoteUUID, view: .summary).results.first?.revision
        #expect(afterRev != nil && beforeRev != afterRev)
    }

    @Test("S-08 & S-09: Rich single-snapshot get --view full, body-verified tags, three-state links, and fencing")
    func richSingleSnapshotGetAndContentFencing() throws {
        let dir = try makeTempDir(prefix: "notes-rich-get")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture
        let service = makeService(storeRoot: dir, config: try loadNotesConfig(in: dir))

        let item = try #require(try service.get(id: Self.richNoteUUID, view: .full).results.first)
        #expect(item.coreDataId == "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICNote/p101")
        #expect(item.checklists?.count == 1)
        #expect(item.tables?.first?.rows == [["Task", "Owner"], ["Reads", "Team"]])
        #expect(item.tags == ["launch"]) // Orphaned `#stale` attachment row not in ZDATA is excluded!
        let statuses = Dictionary(uniqueKeysWithValues: (item.links ?? []).map { ($0.url, $0.status) })
        #expect(statuses["applenotes://showNote?identifier=\(Self.targetNoteUUID)"] == "found")
        #expect(statuses["applenotes://showNote?identifier=B9999999-0000-4000-8000-000000000099"] == "missing")
        #expect(statuses["https://example.test/spec"] == "unknown")
        #expect(item.embeddedTranscripts?.first?.source == "apple_notes")
        #expect(item.embeddedTranscripts?.first?.text == "Ship <now> & verify.")

        // Also accepts x-coredata:// identifier and --wrap-untrusted fencing.
        let fenced = try #require(
            try service.get(
                id: "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICNote/p101",
                view: .full,
                wrapUntrusted: true
            ).results.first
        )
        #expect(fenced.markdown?.hasPrefix("<untrusted-note-content>\n") == true)
        #expect(fenced.markdown?.contains("&lt;tag&gt;") == true)
        #expect(fenced.embeddedTranscripts?.first?.text.contains("&lt;now&gt; &amp; verify.") == true)
    }

    @Test("S-02, S-10 & S-11: Attachment inspect/export guards, SmithVision extraction, and search scan budgets")
    func attachmentInspectExportAndBoundedSearch() async throws {
        let dir = try makeTempDir(prefix: "notes-att-search")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture
        let fakeVision = StubVisionExtractor()
        let fakeHome = dir.appendingPathComponent("FakeHome", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        let exportCtx = SmithPathValidationContext(homeDirectories: [fakeHome], environment: ["HOME": fakeHome.path])
        let service = NotesService(NotesServiceConfiguration(
            storeRootURL: dir,
            config: try loadNotesConfig(in: dir),
            environment: makeFixtureEnv(fda: .granted),
            visionExtractor: fakeVision,
            isNotesAppRunning: { true },
            exportValidationContext: exportCtx
        ))

        let passive = try await service.inspectAttachments(
            noteId: Self.richNoteUUID, attachmentId: Self.scanAttUUID, extractDocument: false
        ).results
        #expect(passive.first?.ocrSummary == "Receipt Total 54.00")
        #expect(passive.first?.extractedDocument == nil)

        let extracted = try await service.inspectAttachments(
            noteId: Self.richNoteUUID, attachmentId: Self.scanAttUUID, extractDocument: true
        ).results
        #expect(extracted.first?.extractedDocument?.barcodes.first?.payload == "QR-42")

        let outPath = fakeHome.appendingPathComponent("Exports/receipt.png")
        let exported = try service.exportAttachments(.init(
            noteId: Self.richNoteUUID, attachmentId: Self.scanAttUUID, outputFilePath: outPath.path
        )).results
        #expect(exported.first?.bytesWritten == 16)
        #expect(FileManager.default.fileExists(atPath: outPath.path))

        let protectedOut = fakeHome.appendingPathComponent("Library/Keychains/leak.png")
        assertSmithError("protected_output_path", exit: .permissionOrGuardBlocked) {
            _ = try service.exportAttachments(.init(
                noteId: Self.richNoteUUID, attachmentId: Self.scanAttUUID, outputFilePath: protectedOut.path
            ))
        }
        assertSmithError("attachment_not_downloaded", exit: .permissionOrGuardBlocked) {
            _ = try service.exportAttachments(.init(
                noteId: Self.richNoteUUID,
                attachmentId: Self.offloadedAttUUID,
                outputFilePath: fakeHome.appendingPathComponent("Exports/missing.png").path
            ))
        }

        let tags = try service.tags(account: "work").results
        #expect(tags.map(\.tag) == ["launch"])

        let cappedSearch = try service.search(NotesSearchQuery(account: "work", metadataScanLimit: 1))
        #expect(cappedSearch.extras.stoppedEarly == true)
        #expect(cappedSearch.outcome.warnings?.isEmpty == false)
    }
}
