@testable import CobbleNotes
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

    @Test("S-03: --direct fails direct_not_allowed (exit 4)")
    func directRefusalEnforcement() async throws {
        let home = try makeTempDir(prefix: "nh")
        defer { try? FileManager.default.removeItem(at: home) }
        let binary = try await TestCLI.buildIfMissing()

        let directOut = try await TestCLI.runIsolated(binary, ["notes", "list", "--direct"], home: home.path)
        #expect(directOut.exitCode == 4)
        #expect(directOut.stdout.contains(#""direct_not_allowed""#))
    }

    @Test("S-04: Account selection enforces alias/UUID equivalence and returns not_found for unknown IDs")
    func accountSelectionEquivalenceAndNotFound() throws {
        let dir = try makeTempDir(prefix: "notes-acct-scope")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture // Keep WAL open during snapshot reads.

        let config = try loadNotesConfig(in: dir)
        let service = makeService(storeRoot: dir, config: config)

        let accts = try service.accounts().results
        #expect(Set(accts.map(\.account)) == Set(["work", "personal"]))
        #expect(accts.first { $0.account == "work" }?.accountId == Self.workAcctUUID)

        let folders = try service.folders(account: "work").results
        #expect(folders.allSatisfy { $0.account == "work" })
        #expect(folders.contains { $0.id == Self.smartFolderUUID && $0.kind == "smart" })

        let byAlias = try service.list(NotesListQuery(account: "work")).results
        let byUUID = try service.list(NotesListQuery(account: Self.workAcctUUID)).results
        #expect(byAlias.map(\.id) == byUUID.map(\.id))
        #expect(!byAlias.map(\.id).contains(Self.personalNoteUUID))

        assertSmithError("not_found", exit: .notFound) {
            _ = try service.get(id: "B9999999-0000-4000-8000-000000000099")
        }
    }

    // Proves Notes JSON names an unaliased Notes Account by its account name, and --account accepts that name.
    @Test("Unaliased accounts read and select by account name instead of UUID")
    func unaliasedAccountsUseAccountName() throws {
        let dir = try makeTempDir(prefix: "notes-acct-name")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture
        let service = makeService(storeRoot: dir)

        #expect(Set(try service.accounts().results.map(\.account)) == Set(["Work iCloud", "On My Mac"]))
        let byName = try service.list(NotesListQuery(account: "work icloud")).results
        #expect(!byName.isEmpty && byName.allSatisfy { $0.account == "Work iCloud" })
        let byUUID = try service.list(NotesListQuery(account: Self.workAcctUUID)).results
        #expect(byName.map(\.id) == byUUID.map(\.id))
        let item = try #require(try service.get(id: Self.richNoteUUID).results.first)
        #expect(item.account == "Work iCloud")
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

        // list leaves out revision; a caller reads it with get before passing --if-revision.
        #expect(allWork.allSatisfy { $0.revision == nil })
        let beforeRev = try service.get(id: Self.targetNoteUUID).results.first?.revision
        try fixture.exec(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1 WHERE ZIDENTIFIER = '\(Self.targetNoteUUID)';"
        )
        let afterRev = try service.get(id: Self.targetNoteUUID).results.first?.revision
        #expect(beforeRev != nil && afterRev != nil && beforeRev != afterRev)
    }

    @Test("S-08 & S-09: Rich single-snapshot get, body-verified tags, three-state links, and fencing")
    func richSingleSnapshotGetAndContentFencing() throws {
        let dir = try makeTempDir(prefix: "notes-rich-get")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        _ = fixture
        let service = makeService(storeRoot: dir, config: try loadNotesConfig(in: dir))

        let item = try #require(try service.get(id: Self.richNoteUUID).results.first)
        // get carries the decoded markdown body only: no duplicate snippet, plain text, or Core Data ID.
        #expect(item.markdown?.isEmpty == false && item.snippet == nil && item.revision != nil)
        let keys = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any]
        ).keys
        #expect(keys.contains("markdown") && !keys.contains("plainText") && !keys.contains("coreDataId"))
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
                wrapUntrusted: true
            ).results.first
        )
        #expect(fenced.markdown?.hasPrefix("<untrusted-note-content>\n") == true)
        #expect(fenced.markdown?.contains("&lt;tag&gt;") == true)
        #expect(fenced.embeddedTranscripts?.first?.text.contains("&lt;now&gt; &amp; verify.") == true)
        #expect(fenced.checklists?.first?.text.hasPrefix("<untrusted-note-content>") == true)
        #expect(fenced.tables?.first?.rows[0][0].hasPrefix("<untrusted-note-content>") == true)
        #expect(fenced.links?.first?.text?.hasPrefix("<untrusted-note-content>") == true)
        #expect(fenced.links?.map(\.url) == item.links?.map(\.url))
        #expect(fenced.embeddedTranscripts?.first?.segments.first?.text.hasPrefix("<untrusted-note-content>") == true)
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
        #expect(tags.map(\.tag) == ["launch", "stale"])

        let cappedSearch = try service.list(NotesListQuery(account: "work", metadataScanLimit: 1))
        #expect(cappedSearch.extras.stoppedEarly == true)
        #expect(cappedSearch.outcome.warnings?.isEmpty == false)
    }
}

extension NotesSQLiteReadAcceptanceTests {
    @Test("Required safety columns fail closed even when competing account columns exist", arguments: [
        "ZACCOUNT8", "ZACCOUNT7", "ZSERVERSHAREDATA", "ZMARKEDFORDELETION", "ZFOLDERTYPE", "ZSMARTFOLDERQUERYJSON"
    ])
    func missingSafetyColumn(_ column: String) throws {
        let dir = try makeTempDir(prefix: "notes-schema")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        try fixture.exec("""
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZACCOUNT3 = ZACCOUNT7, ZACCOUNT4 = ZACCOUNT8;
        ALTER TABLE ZICCLOUDSYNCINGOBJECT DROP COLUMN \(column);
        """)
        assertSmithError("notes_schema_unsupported", exit: .runtimeOrUncertainFailure) {
            _ = try makeService(storeRoot: dir).list()
        }
    }

    @Test("SQL tags exceed 500 Notes and exclude deleted items and descendants of trashed folders")
    func unboundedTagsAndAncestorTrash() throws {
        let dir = try makeTempDir(prefix: "notes-tags")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        try fixture.seedBulkTags()
        let service = makeService(storeRoot: dir)
        let tags = try service.tags(account: Self.workAcctUUID)
        #expect(tags.results.first { $0.tag == "work" }?.noteCount == 501)
        #expect(tags.outcome.warnings?.isEmpty ?? true)
        #expect(!tags.results.contains { ["hidden", "gone", "removed"].contains($0.tag) })
        #expect(!(try service.list()).results.contains { $0.id == Self.targetNoteUUID })
        #expect(try service.list(.init(folder: "Child")).results.isEmpty)
        let includingTrash = try service.list(.init(folder: "Child", includeTrashed: true))
        #expect(includingTrash.results.map(\.id) == [Self.targetNoteUUID])
        #expect(try service.list(.init(query: "Target Note", folder: "Child")).results.isEmpty)
        let searched = try service.list(.init(query: "Target Note"))
        #expect(!searched.results.contains { $0.id == Self.targetNoteUUID })
    }

    @Test("Oversized tables are omitted with warnings and fail closed during rich preservation")
    func oversizedTableReadAndPreservation() throws {
        let dir = try makeTempDir(prefix: "notes-table")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        let oversized = try NotesProtobufFixtures.oversizedTableMergeableData()
        try fixture.bindInsert("UPDATE ZICCLOUDSYNCINGOBJECT SET ZMERGEABLEDATA1 = ? WHERE Z_PK = 501;",
                               bindings: [oversized])
        let service = makeService(storeRoot: dir)
        let page = try service.get(id: Self.richNoteUUID)
        #expect(page.results.first?.tables == nil)
        #expect(page.outcome.warnings?.contains { $0.contains(Self.tableAttUUID) } == true)
        let list = try service.list()
        #expect(list.results.first { $0.id == Self.richNoteUUID }?.tables == nil)
        let bridge = NotesShortcutsBridge(serviceConfiguration: service.configuration)
        assertSmithError("rich_content_protected", exit: .permissionOrGuardBlocked) {
            _ = try bridge.readState(.init(id: Self.richNoteUUID, action: "append"))
        }
    }

    @Test("Revision changes on a lower-version live attachment edit and ignores deleted attachment edits")
    func revisionSumsLiveAttachments() throws {
        let dir = try makeTempDir(prefix: "notes-att-rev")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        let service = makeService(storeRoot: dir)
        func revision() throws -> String {
            try #require(try service.get(id: Self.richNoteUUID).results.first?.revision)
        }
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = 20 WHERE Z_PK = 503;")
        let before = try revision()
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = 3 WHERE Z_PK = 501;")
        let after = try revision()
        #expect(before != after)
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZMARKEDFORDELETION = 1 WHERE Z_PK = 501;")
        let afterDeletion = try revision()
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = 30 WHERE Z_PK = 501;")
        #expect(try revision() == afterDeletion)
    }
}

extension NotesSQLiteReadAcceptanceTests {
    @Test("Attachment batch exports preserve colliding names and distinguish previews from offline files")
    func batchExportCollisionAndPreview() throws {
        let dir = try makeTempDir(prefix: "notes-export")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        let previews = dir.appendingPathComponent("Accounts/\(Self.workAcctUUID)/Previews")
        let duplicateID = "C5000000-0000-4000-8000-000000000005"
        let reservedName = "\(duplicateID)-receipt.png"
        try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        let media = dir.appendingPathComponent("Accounts/\(Self.workAcctUUID)/Media/\(Self.mediaScanUUID)/1_GEN")
        try Data("reserved fallback".utf8).write(to: media.appendingPathComponent(reservedName))
        try Data("preview".utf8).write(to: previews.appendingPathComponent(duplicateID + "-preview.png"))
        try fixture.exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT6, ZFILENAME, ZGENERATION1)
        SELECT 402, 11, 1, ZIDENTIFIER, 1, '\(reservedName)', '1_GEN'
        FROM ZICCLOUDSYNCINGOBJECT WHERE Z_PK = 401;
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZNOTE, ZMEDIA, ZTYPEUTI)
        VALUES (505, 5, 1, 'C6000000-0000-4000-8000-000000000006', 101, 402, 'public.png'),
               (506, 5, 1, '\(duplicateID)', 101, 401, 'public.png');
        """)
        // Give the last attachment a filename but no original, so the preview inherits the colliding basename.
        try fixture.exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT6, ZFILENAME)
        VALUES (403, 11, 1, 'no-local-original', 1, 'receipt.png');
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZMEDIA = 403 WHERE Z_PK = 506;
        """)
        let service = makeService(storeRoot: dir)
        let exported = try service.exportAttachments(.init(
            noteId: Self.richNoteUUID, outputDirectoryPath: dir.appendingPathComponent("out").path, overwrite: true
        ))
        #expect(exported.results.count == 3)
        #expect(exported.outcome.warnings?.contains { $0.contains(Self.offloadedAttUUID) } == true)
        let original = try #require(exported.results.first { $0.id == Self.scanAttUUID })
        let preview = try #require(exported.results.first { $0.id == duplicateID })
        #expect(original.preview == nil && preview.preview == true)
        #expect(URL(fileURLWithPath: preview.path).lastPathComponent == "\(duplicateID)-receipt-2.png")
        #expect(try Data(contentsOf: URL(fileURLWithPath: original.path)) == Data(repeating: 0x89, count: 16))
        #expect(try String(contentsOfFile: preview.path, encoding: .utf8) == "preview")
        let reserved = try #require(exported.results.first { $0.path.hasSuffix(reservedName) })
        #expect(try String(contentsOfFile: reserved.path, encoding: .utf8) == "reserved fallback")

        try FileManager.default.removeItem(at: media)
        try FileManager.default.removeItem(at: previews)
        assertSmithError("attachment_not_downloaded", exit: .permissionOrGuardBlocked) {
            _ = try service.exportAttachments(.init(
                noteId: Self.richNoteUUID, outputDirectoryPath: dir.appendingPathComponent("out").path, overwrite: true
            ))
        }
    }

    @Test("Whole-note extraction uses the stored UTType and invokes the URL extractor")
    func inspectRecognizableAttachmentByUTType() async throws {
        let dir = try makeTempDir(prefix: "notes-uti")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try seedMultiAccountFixture(in: dir)
        let media = dir.appendingPathComponent("Accounts/\(Self.workAcctUUID)/Media/\(Self.mediaScanUUID)/1_GEN")
        try FileManager.default.moveItem(at: media.appendingPathComponent("receipt.png"),
                                         to: media.appendingPathComponent("receipt.data"))
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZFILENAME = 'receipt.data' WHERE Z_PK = 401;")
        let service = NotesService(.init(storeRootURL: dir, environment: makeFixtureEnv(fda: .granted),
                                         visionExtractor: StubVisionExtractor(), isNotesAppRunning: { true }))
        let inspected = try await service.inspectAttachments(noteId: Self.richNoteUUID, extractDocument: true)
        let scan = try #require(inspected.results.first { $0.id == Self.scanAttUUID })
        #expect(scan.extractedDocument?.text == "Extracted from receipt.data")
        try fixture.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZTYPEUTI = 'public.plain-text' WHERE Z_PK = 503;")
        let skipped = try await service.inspectAttachments(noteId: Self.richNoteUUID, extractDocument: true)
        #expect(skipped.results.allSatisfy { $0.extractedDocument == nil })
        let drawingID = try fixture.seedDrawingPreview(in: dir, accountUUID: Self.workAcctUUID)
        let withDrawing = try await service.inspectAttachments(noteId: Self.richNoteUUID, extractDocument: true)
        let drawing = try #require(withDrawing.results.first { $0.id == drawingID })
        #expect(drawing.extractedDocument?.text == "Extracted from FallbackImage.png")
    }
}
