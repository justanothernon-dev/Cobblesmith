@testable import CobbleNotes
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
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: outURL)
        }

        await expectNotesSmithError("uncertain_write", exit: .runtimeOrUncertainFailure, retrySafe: false) {
            _ = try await bridge.createMarkdown(
                title: "Intended Title", body: "## Plan\nExpected body", folder: "Engineering", account: "work"
            )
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

        harness.controller.onRun = { request, inputFiles, outURL, _ in
            #expect(request["action"] == "add-file")
            try #require(inputFiles.count == 2)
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
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: outURL)
        }

        let page = try await bridge.attach(
            id: noteId, fileData: Data("caller-owned".utf8), filename: "report.txt", ifRevision: nil
        )
        #expect(page.results.first?.action == "attach")
        let staged = try #require(observedInputPath)
        #expect(!FileManager.default.fileExists(atPath: staged))
        #expect(NotesShortcutsBridge.maxInlineAttachmentBytes == 25 * 1_024 * 1_024)
        await expectNotesSmithError("attachment_too_large", exit: .usageError) {
            let oversized = Data(count: NotesShortcutsBridge.maxInlineAttachmentBytes + 1)
            _ = try await bridge.attach(id: noteId, fileData: oversized, filename: "report.txt", ifRevision: nil)
        }
        #expect(harness.controller.runCount == 1)

        await expectNotesSmithError("invalid_attachment_file", exit: .usageError) {
            _ = try await bridge.attach(
                id: noteId, fileData: Data("nope".utf8), filename: "../escape.txt", ifRevision: nil
            )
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
            _ = try await coordinator.trashFolder(target: "Engineering", account: "work")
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
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: outURL)
        }

        let created = try await bridge.createMarkdown(
            title: nil, body: "**Weekly** plan\n- Ship native notes", folder: nil, account: "work"
        )
        let receipt = try #require(created.results.first)
        #expect(receipt.id == "90300000-0000-4000-8000-000000000903" && receipt.engine == "shortcuts")
    }
}

extension NotesReviewHardeningTests {
    @Test("Immutable snapshots reject file changes and WAL stat failures")
    func immutableFingerprintAndSidecarFailures() throws {
        let harness = try WriteTestHarness(cleanQuitBeforeStart: true)
        defer { harness.cleanup() }
        let locator = NotesStoreLocator(harness.serviceConfig)
        let database = harness.rootURL.appendingPathComponent("NoteStore.sqlite")
        let walPath = database.path + "-wal"
        if FileManager.default.fileExists(atPath: walPath) {
            let attrs = try FileManager.default.attributesOfItem(atPath: walPath)
            try #require((attrs[.size] as? NSNumber)?.intValue == 0)
            try FileManager.default.removeItem(atPath: walPath)
        }
        #expect(try locator.withSnapshot { _ in true })
        #expect(!FileManager.default.fileExists(atPath: walPath))

        let changed = #expect(throws: SmithError.self) {
            try locator.withSnapshot { _ in
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                      ofItemAtPath: database.path)
            }
        }
        #expect(changed?.code == "notes_store_not_ready")
        try FileManager.default.createSymbolicLink(atPath: walPath, withDestinationPath: walPath)
        let unreadable = #expect(throws: SmithError.self) { try locator.withSnapshot { _ in true } }
        #expect(unreadable?.code == "notes_store_not_ready")
        #expect(unreadable?.message.contains("could not be inspected") == true)
    }

    @Test("The retired store environment override cannot redirect Notes")
    func ignoresRetiredStoreOverride() {
        let key = "COBBLE_NOTES_" + "TEST_STORE_ROOT"
        let previous = ProcessInfo.processInfo.environment[key]
        setenv(key, "/tmp/unused-notes-store", 1)
        defer {
            if let previous { setenv(key, previous, 1) } else { unsetenv(key) }
        }
        let locator = NotesStoreLocator(.init())
        #expect(locator.storeRootURL == NotesStoreLocator.defaultStoreRootURL())
        #expect(locator.storeRootURL.path != "/tmp/unused-notes-store")
    }
}

extension NotesReviewHardeningTests {
    @Test("Shortcut uniqueness excludes trashed matches and counts locked or undecodable cross-account duplicates",
          arguments: [false, true])
    func shortcutUniquenessAcrossAccounts(locked: Bool) async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let id = NotesWriteCoordinatorUnitTests.richNoteUUID
        let bridge = harness.makeBridge(scopeRule: .init(level: "rw", accounts: ["work"]))
        let output = harness.writeHarness.rootURL.appendingPathComponent("unique.pdf")
        try store.exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT8, ZFOLDERTYPE, ZPARENT)
        VALUES (801, 15, 1, 'trash', 2, 1, NULL), (802, 15, 1, 'child', 2, 0, 801);
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZTITLE1 = 'Rich Title', ZFOLDER = 802 WHERE Z_PK = 122;
        UPDATE ZICNOTEDATA SET ZDATA = (SELECT ZDATA FROM ZICNOTEDATA WHERE ZNOTE = 111) WHERE ZNOTE = 122;
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZTITLE1 = 'Rich Title', ZMARKEDFORDELETION = 1 WHERE Z_PK = 113;
        """)
        harness.controller.onRun = { request, _, out, _ in
            if request["action"] == "export-pdf" {
                try Data("%PDF-1.7".utf8).write(to: out)
            } else {
                try store.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZISPINNED = 1 WHERE Z_PK = 111;")
                try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: out)
            }
        }
        #expect(try await bridge.setPinned(id: id, pinned: true, ifRevision: nil).results.first?.action == "pin")
        #expect(try await bridge.exportPDF(id: id, outputPath: output.path, overwrite: true).results.count == 1)
        try store.exec("""
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZFOLDER = 13, ZISPASSWORDPROTECTED = \(locked ? 1 : 0) WHERE Z_PK = 122;
        UPDATE ZICNOTEDATA SET ZDATA = X'DEAD' WHERE ZNOTE = 122;
        """)
        let pinError = await #expect(throws: SmithError.self) {
            try await bridge.setPinned(id: id, pinned: false, ifRevision: nil)
        }
        let pdfError = await #expect(throws: SmithError.self) {
            try await bridge.exportPDF(id: id, outputPath: output.path, overwrite: true)
        }
        for error in [pinError, pdfError] {
            #expect(error?.code == "notes_shortcut_refused")
            #expect(error?.message.contains("personal") == false)
            #expect(error?.message.contains(ShortcutsTestHarness.personalNoteUUID) == false)
        }
        #expect(harness.controller.runCount == 2)
    }

    @Test("Locked Note readback is returned immediately")
    func lockedReadbackStopsPolling() async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        var attempts = 0
        let failure = await #expect(throws: SmithError.self) {
            let _: (value: Int, attempts: Int) = try await bridge.pollReadback("pin") {
                attempts += 1
                throw NotesErrors.noteLocked
            }
        }
        #expect(failure?.code == "note_locked")
        #expect(attempts == 1)
    }

    @Test("Deleted attachments do not block title-only updates")
    func deletedAttachmentDoesNotBlockUpdate() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.store)
        try store.exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZTYPEUTI, ZMARKEDFORDELETION)
        VALUES (700, 5, 1, 110, 'public.png', 1);
        """)
        let page = try await harness.coordinator.update(
            id: NotesWriteCoordinatorUnitTests.plainNoteUUID, title: "New title", body: nil, ifRevision: nil
        )
        #expect(page.results.first?.title == "New title")
    }
}
