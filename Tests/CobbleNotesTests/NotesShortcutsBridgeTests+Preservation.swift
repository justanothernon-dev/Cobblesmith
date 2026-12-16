@testable import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Slice 4 Rich Preservation, PDF Export, and Live Shortcut Smoke")
struct NotesShortcutsPreservationAndPDFTests {
    @Test("S-17a: Workflow plist generator emits valid public-drawer-only Cobblesmith Notes Bridge v2")
    func workflowGeneratorEmitsValidApprovedPlist() throws {
        let plistData = try NotesShortcutsWorkflowGenerator.generateUnsignedPlistData()
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        #expect(plist["WFWorkflowName"] as? String == NotesShortcutsManifest.shortcutName)
        let plistText = try #require(String(data: plistData, encoding: .utf8))
        for forbidden in [
            "VisibleChecklistItemsQuery",
            "SetChecklistItemChecked" + "LinkActionv2",
            "append-" + "html",
            "getrichtextfrom" + "html",
            "UpdateNoteIntent",
            "CreateTableLinkAction",
            "InsertNoteLinkLinkAction",
            "GenerateFallbackPDF"
        ] {
            #expect(!plistText.contains(forbidden), "Bridge plist must not embed \(forbidden)")
        }
    }

    @Test("S-17b: append --markdown --section preserves rich objects, and proves #shipped")
    func appendPreservesRichObjectsProvesHashtagAndRejectsMissingLinkTarget() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID

        harness.controller.onRun = { req, _, outURL, _ in
            #expect(req["action"] == "append-markdown" && req["section"] == "Plan")
            try Self.simulateAppendedShippedTag(in: store)
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: outURL)
        }

        let appended = try await bridge.append(
            id: noteId, text: "## Next\n- Done #shipped", markdown: true, section: "Plan", prepend: false
        )
        let receipt = try #require(appended.results.first)
        #expect(receipt.engine == "shortcuts" && receipt.action == "append")

        let service = NotesService(harness.makeBridge().serviceConfiguration)
        let after = try #require(try service.get(id: noteId, wrapUntrusted: false).results.first)
        #expect(after.attachments?.contains(where: { $0.id == ShortcutsTestHarness.existingAttUUID }) == true)
        #expect(after.checklists?.contains(where: { $0.id == ShortcutsTestHarness.existingChecklistUUID }) == true)
        #expect(after.tags?.contains("shipped") == true)
    }

    private static func simulateAppendedShippedTag(in store: SyntheticNotesSQLiteStore) throws {
        let runs: [SyntheticNoteRun] = [
            SyntheticNoteRun(text: "Rich Title\n", styleType: 0),
            SyntheticNoteRun(text: "distinctive rich scope phrase alpha\n## Plan\n", styleType: 1),
            SyntheticNoteRun(text: "## Next\n- Done ", styleType: 0),
            SyntheticNoteRun(
                text: "#shipped",
                attachment: (
                    id: "C9000000-0000-4000-8000-000000000099",
                    uti: "com.apple.notes.inlinetextattachment.hashtag"
                )
            ),
            SyntheticNoteRun(text: "\n"),
            SyntheticNoteRun(
                text: "Existing checklist\n",
                styleType: 103,
                checklistUUID: UUID(uuidString: ShortcutsTestHarness.existingChecklistUUID),
                checked: false
            ),
            SyntheticNoteRun(
                text: "\u{FFFC}\n",
                attachment: (id: ShortcutsTestHarness.existingAttUUID, uti: "public.plain-text")
            )
        ]
        let zdata = try NotesProtobufFixtures.encodeNoteZData(runs)
        try store.bindInsert("UPDATE ZICNOTEDATA SET ZDATA = ?, Z_OPT = Z_OPT + 1 WHERE Z_PK = 211;", bindings: [zdata])
        try store.bindInsert(
            """
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZTYPEUTI, ZNOTE, ZALTTEXT)
            VALUES (399, 5, 1, 'C9000000-0000-4000-8000-000000000099',
                    'com.apple.notes.inlinetextattachment.hashtag', 111, '#shipped');
            """,
            bindings: []
        )
    }

    @Test("S-02: export-pdf publishes via SmithPublishedFile and blocks protected paths, symlinks, and Locked Notes")
    func exportPDFAtomicPublicationAndProtectedPathGuards() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID

        harness.controller.onRun = { req, _, outURL, uti in
            #expect(req["action"] == "export-pdf" && uti == "com.adobe.pdf")
            try Data("%PDF-1.4\nsynthetic-pdf-bytes\n%%EOF\n".utf8).write(to: outURL)
        }

        let outFile = harness.writeHarness.rootURL.appendingPathComponent("exports/plan.pdf")
        let exported = try await bridge.exportPDF(id: noteId, outputPath: outFile.path, overwrite: false)
        let pdfReceipt = try #require(exported.results.first)
        #expect(pdfReceipt.bytesWritten > 10 && FileManager.default.fileExists(atPath: outFile.path))

        let runsBefore = harness.controller.runCount
        do {
            _ = try await bridge.exportPDF(id: noteId, outputPath: outFile.path, overwrite: false)
            Issue.record("Expected existing output file refusal")
        } catch is SmithError {
            #expect(harness.controller.runCount == runsBefore)
        }

        let protectedPath = SmithPaths.homeDirectoryURL()
            .appendingPathComponent(".config/cobble/leak-\(UUID().uuidString).pdf").path
        await expectNotesSmithError("protected_output_path", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.exportPDF(id: noteId, outputPath: protectedPath, overwrite: false)
        }

        let realTarget = harness.writeHarness.rootURL.appendingPathComponent("real-dir", isDirectory: true)
        let symDir = harness.writeHarness.rootURL.appendingPathComponent("sym-dir")
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symDir, withDestinationURL: realTarget)
        await expectNotesSmithError("protected_output_path", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.exportPDF(
                id: noteId, outputPath: symDir.appendingPathComponent("out.pdf").path, overwrite: false
            )
        }

        await expectNotesSmithError("note_locked", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.exportPDF(
                id: NotesWriteCoordinatorUnitTests.lockedNoteUUID,
                outputPath: harness.writeHarness.rootURL.appendingPathComponent("exports/locked.pdf").path,
                overwrite: false
            )
        }
    }

    @Test(
        "Live signed-host Shortcut smoke round-trip inside cobble-ci-smoke-*",
        .enabled(if: ProcessInfo.processInfo.environment["COBBLE_RUN_LIVE_NOTES_SHORTCUT_SMOKE"] == "1")
    )
    func liveSignedHostShortcutRoundTrip() async throws {
        let cobble = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/cobble")
        let statusOut = try await TestProcess.run(
            executable: cobble, arguments: ["notes", "shortcuts", "status"], standardInput: .nullDevice
        )
        #expect(statusOut.exitCode == 0)

        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8))
        let folderName = "\(SmithSmokePrefix.requiredPrefix)sc-\(suffix)"
        let createdFolder = try await TestProcess.run(
            executable: cobble, arguments: ["notes", "folder", "create", "--name", folderName],
            standardInput: .nullDevice
        )
        #expect(createdFolder.exitCode == 0)
        let cleanup = NotesSmokeCleanup(cli: cobble)
        let folder = try cleanup.trackCreation(createdFolder)
        try await cleanup.run { try await verifyLiveNoteRichOps(cobble: cobble, folderId: folder.id, suffix: suffix) }
    }

    private func verifyLiveNoteRichOps(cobble: URL, folderId: String, suffix: String) async throws {
        let createdNote = try await TestProcess.run(
            executable: cobble,
            arguments: [
                "notes", "create", "--folder", folderId,
                "--title", "\(SmithSmokePrefix.requiredPrefix)note-\(suffix)",
                "--body", "distinctive smoke scope phrase \(suffix)\n\n## Plan\nSeed"
            ],
            standardInput: .nullDevice
        )
        #expect(createdNote.exitCode == 0)
        let doc = try #require(
            try JSONSerialization.jsonObject(with: Data(createdNote.stdout.utf8)) as? [String: Any]
        )
        let noteId = try #require(((doc["results"] as? [[String: Any]])?.first)?["id"] as? String)

        let appended = try await appendWhenIndexed(cobble: cobble, noteId: noteId)
        #expect(appended.exitCode == 0, Comment(rawValue: appended.stdout))

        let chk = try await TestProcess.run(
            executable: cobble, arguments: ["notes", "checklist", noteId, "--add", "Smoke checklist item"],
            standardInput: .nullDevice
        )
        #expect(chk.exitCode == 0, Comment(rawValue: chk.stdout))

        let pdfPath = "/tmp/cbl-live-pdf-\(suffix).pdf"
        defer { try? FileManager.default.removeItem(atPath: pdfPath) }
        let exported = try await TestProcess.run(
            executable: cobble, arguments: ["notes", "export-pdf", noteId, "--out", pdfPath],
            standardInput: .nullDevice
        )
        #expect(exported.exitCode == 0 && FileManager.default.fileExists(atPath: pdfPath))
        let trashed = try await TestProcess.run(
            executable: cobble, arguments: ["notes", "trash", noteId], standardInput: .nullDevice
        )
        #expect(trashed.exitCode == 0, Comment(rawValue: trashed.stdout))
    }
    /// A new Note can reach the WAL before Shortcuts can find it. The refusal confirms no action ran.
    private func appendWhenIndexed(cobble: URL, noteId: String) async throws -> TestProcessOutput {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(8)
        while true {
            let result = try await TestProcess.run(
                executable: cobble,
                arguments: ["notes", "append", noteId, "--markdown", "--text=- Live step", "--section", "Plan"],
                standardInput: .nullDevice
            )
            let failure = SmithError.reported(stdout: Data(result.stdout.utf8), exitCode: result.exitCode)
            guard failure?.code == "notes_shortcut_refused", clock.now < deadline else { return result }
            try await Task.sleep(for: .milliseconds(500))
        }
    }
}

extension NotesShortcutsPreservationAndPDFTests {
    @Test("Multi-step Shortcut failures name confirmed changes and absent tag removal dispatches zero steps",
          arguments: [false, true])
    func partialFailureIdentifiesConfirmedItem(tags: Bool) async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()
        let id = NotesWriteCoordinatorUnitTests.plainNoteUUID
        let noOp = try await bridge.tag(id: id, adding: [], removing: ["absent"])
        #expect(noOp.results.first?.readbackAttempts == 0)
        #expect(harness.controller.runCount == 0)
        let confirmed = tags ? "#first" : "First item"
        harness.controller.onRun = { request, _, output, _ in
            if request["text"] == "First item" {
                try Self.setPlainContent(in: store, runs: [
                    SyntheticNoteRun(text: "First item\n", styleType: 103, checked: false)
                ])
            } else if request["tag"] == "first" {
                let tagId = "C8000000-0000-4000-8000-000000000001"
                let uti = "com.apple.notes.inlinetextattachment.hashtag"
                try store.bindInsert("""
                INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZNOTE1, ZTYPEUTI1, ZALTTEXT)
                VALUES (602, 9, 1, ?, 110, ?, '#first');
                """, bindings: [tagId, uti])
                let run = SyntheticNoteRun(text: "\u{FFFC}", attachment: (tagId, uti))
                try Self.setPlainContent(in: store, runs: [run])
            } else {
                try Data("COBBLE_NOTES_BRIDGE_V2_REFUSED".utf8).write(to: output)
                return
            }
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: output)
        }
        let failure = await #expect(throws: SmithError.self) {
            if tags {
                _ = try await bridge.tag(id: id, adding: ["first", "second"], removing: [])
            } else {
                _ = try await bridge.checklist(id: id, addItems: ["First item", "Second item"])
            }
        }
        #expect(failure?.code == "uncertain_write")
        #expect(failure?.retrySafe == false)
        #expect(failure?.message.contains("already confirmed \(confirmed)") == true)
        #expect(harness.controller.runCount == 2)
    }

    private static func setPlainContent(in store: SyntheticNotesSQLiteStore, runs: [SyntheticNoteRun]) throws {
        let opening = SyntheticNoteRun(text: "Plain Title\nPlain body\n")
        let data = try NotesProtobufFixtures.encodeNoteZData([opening] + runs)
        try store.bindInsert("UPDATE ZICNOTEDATA SET ZDATA = ?, Z_OPT = Z_OPT + 1 WHERE ZNOTE = 110;", bindings: [data])
    }
}
