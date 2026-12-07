import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Review Hardening Regressions")
struct NotesReviewHardeningTests {
    @Test("create --markdown never claims or moves an unrelated newly synced Note")
    func createMarkdownDoesNotClaimUnrelatedNote() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()

        harness.controller.onRun = { _, _, outURL, _ in
            try store.bindInsert(
                """
                INSERT INTO ZICCLOUDSYNCINGOBJECT (
                    Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZTITLE1, ZSNIPPET, ZACCOUNT7, ZFOLDER,
                    ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED, ZISPINNED, ZMARKEDFORDELETION
                ) VALUES (901, 12, 1, '90100000-0000-4000-8000-000000000901', 'Unrelated iCloud Sync',
                          'Something else entirely', 1, 10, 780000000, 780000000, 0, 0, 0);
                """,
                bindings: []
            )
            try Data("COBBLE_NOTES_BRIDGE_V1_OK".utf8).write(to: outURL)
        }

        await expectNotesSmithError("uncertain_write", exit: .runtimeOrUncertainFailure, retrySafe: false) {
            _ = try await bridge.createMarkdown(NotesCreateRequest(
                title: "Intended Title", body: "## Plan\nExpected body", markdown: true, account: "work",
                folder: "Engineering"
            ))
        }
        #expect(harness.writeHarness.bridge.callCount == 0)
    }

    @Test("shortcuts install never pins a pre-existing Shortcut when import times out")
    func shortcutsInstallDoesNotPinPreexistingShortcutOnTimeout() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: false)
        defer { harness.cleanup() }
        let preexistingUUID = "DEAD0000-0000-4000-8000-000000000001"
        harness.controller.installed = [
            InstalledShortcutInfo(name: NotesShortcutsManifest.shortcutName, uuid: preexistingUUID)
        ]
        let bridge = harness.makeBridge()

        await expectNotesSmithError(
            "notes_shortcut_import_timeout", exit: .runtimeOrUncertainFailure, retrySafe: true
        ) {
            _ = try await bridge.install(callerInteractiveTTY: true, scopeRule: nil, pollTimeoutMilliseconds: 100)
        }
        #expect(!FileManager.default.fileExists(atPath: harness.manifestURL.path))
    }

    @Test("attach with caller-read inline bytes stages a private temp file and removes it")
    func attachInlineBytesStagesAndCleansUp() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID
        var observedInputPath: String?

        harness.controller.onRun = { _, inputFiles, outURL, _ in
            #expect(inputFiles.count == 2)
            observedInputPath = inputFiles[1].path
            #expect(inputFiles[1].lastPathComponent == "report.txt")
            #expect((try? Data(contentsOf: inputFiles[1])) == Data("caller-owned".utf8))
            try store.bindInsert(
                """
                INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZTYPEUTI, ZNOTE, ZTITLE)
                VALUES (902, 5, 1, '90200000-0000-4000-8000-000000000902', 'public.plain-text', 111, 'report.txt');
                """,
                bindings: []
            )
            try Data("COBBLE_NOTES_BRIDGE_V1_OK".utf8).write(to: outURL)
        }

        let page = try await bridge.attach(NotesAttachRequest(
            id: noteId, fileName: "report.txt", fileData: Data("caller-owned".utf8)
        ))
        #expect(page.results.first?.action == "attach")
        let staged = try #require(observedInputPath)
        #expect(!FileManager.default.fileExists(atPath: staged))

        await expectNotesSmithError("invalid_attachment_file", exit: .usageError) {
            _ = try await bridge.attach(NotesAttachRequest(
                id: noteId, fileName: "../escape.txt", fileData: Data("nope".utf8)
            ))
        }
    }

    @Test("applenotes:note/<uuid> links resolve as kind note with found/missing status")
    func appleNotesNoteSchemeLinksResolve() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let targetUUID = ShortcutsTestHarness.peerWorkNoteUUID
        let missingUUID = "99990000-0000-4000-8000-000000000999"
        let runs: [SyntheticNoteRun] = [
            SyntheticNoteRun(text: "Link Host\n", styleType: 0),
            SyntheticNoteRun(text: "Found", link: "applenotes:note/\(targetUUID.lowercased())"),
            SyntheticNoteRun(text: " and "),
            SyntheticNoteRun(text: "Missing", link: "applenotes://note/\(missingUUID.lowercased())"),
            SyntheticNoteRun(text: "\n")
        ]
        let zdata = try NotesProtobufFixtures.encodeNoteZData(runs)
        try store.bindInsert("UPDATE ZICNOTEDATA SET ZDATA = ? WHERE Z_PK = 211;", bindings: [zdata])

        let service = NotesService(harness.makeBridge().serviceConfiguration)
        let item = try #require(
            try service.get(id: NotesWriteCoordinatorUnitTests.richNoteUUID, view: .full).results.first
        )
        let links = try #require(item.links)
        let found = try #require(links.first { $0.text == "Found" })
        #expect(found.kind == "note" && found.status == "found" && found.targetNoteId == targetUUID)
        let missing = try #require(links.first { $0.text == "Missing" })
        #expect(missing.kind == "note" && missing.status == "missing" && missing.targetNoteId == missingUUID)
    }

    @Test("folder trash refuses folders containing a Locked or shared Note")
    func folderTrashRefusesLockedOrSharedNote() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let coordinator = harness.coordinator

        await expectNotesSmithError("note_locked", exit: .permissionOrGuardBlocked) {
            _ = try await coordinator.trashFolder(NotesFolderTrashRequest(folder: "Engineering", account: "work"))
        }
    }

    @Test("search paging resumes without skipping Notes after contentDecodeLimit")
    func searchCursorDoesNotSkipUncheckedNotes() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let service = NotesService(harness.makeBridge().serviceConfiguration)
        let page1 = try service.search(NotesSearchQuery(
            query: "nonexistent-needle-xyz", limit: 10, contentDecodeLimit: 1
        ))
        #expect(page1.extras.stoppedEarly == true)
        #expect(page1.extras.scannedCount == 1)
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try service.search(NotesSearchQuery(
            query: "nonexistent-needle-xyz", limit: 10, cursor: cursor, contentDecodeLimit: 10
        ))
        #expect((page2.extras.scannedCount ?? 0) >= 1)
    }

    @Test("checklist --item --state --dry-run fails closed with notes_intent_unavailable")
    func checklistStateDryRunFailsClosed() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge(checklistStateSupported: true)

        await expectNotesSmithError("notes_intent_unavailable", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.checklist(NotesChecklistRequest(
                id: NotesWriteCoordinatorUnitTests.richNoteUUID,
                itemTarget: "Existing checklist",
                state: .check,
                dryRun: true
            ))
        }
    }

    @Test("create --markdown without --title matches a Note whose rendered title strips Markdown syntax")
    func createMarkdownMatchesFormattedBodyWithoutExplicitTitle() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()

        harness.controller.onRun = { _, _, outURL, _ in
            try store.bindInsert(
                """
                INSERT INTO ZICCLOUDSYNCINGOBJECT (
                    Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZTITLE1, ZSNIPPET, ZACCOUNT7, ZFOLDER,
                    ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED, ZISPINNED, ZMARKEDFORDELETION
                ) VALUES (903, 12, 1, '90300000-0000-4000-8000-000000000903', 'Weekly plan',
                          'Ship native notes', 1, 10, 780000000, 780000000, 0, 0, 0);
                """,
                bindings: []
            )
            try Data("COBBLE_NOTES_BRIDGE_V1_OK".utf8).write(to: outURL)
        }

        let created = try await bridge.createMarkdown(NotesCreateRequest(
            title: nil, body: "**Weekly** plan\n- Ship native notes", markdown: true, account: "work"
        ))
        let receipt = try #require(created.results.first)
        #expect(receipt.id == "90300000-0000-4000-8000-000000000903" && receipt.engine == "shortcuts")
    }
}
