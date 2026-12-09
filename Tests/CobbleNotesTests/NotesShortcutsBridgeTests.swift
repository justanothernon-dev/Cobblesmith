@testable import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Slice 4 Opt-In macOS 27 Shortcuts Capability and Manifest Guards")
struct NotesShortcutsBridgeTests {
    @Test("S-16a: Missing notes-shortcuts.json refuses rich commands")
    func missingManifestRefusesRichCommands() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: false)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID

        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.append(
                id: noteId, text: "Hi", markdown: false, section: nil, prepend: false, ifRevision: nil
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(id: noteId, pinned: true, ifRevision: nil)
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.attach(
                id: noteId, fileData: Data("payload".utf8), filename: "note.txt", ifRevision: nil
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.checklist(id: noteId, addItems: ["One"], ifRevision: nil)
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.createTable(id: noteId, csv: "A,B\n1,2", name: nil, ifRevision: nil)
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.mutateTags(id: noteId, tags: ["ship"], adding: true, ifRevision: nil)
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.addLink(
                id: noteId, targetNoteId: ShortcutsTestHarness.peerWorkNoteUUID, label: nil, ifRevision: nil
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.exportPDF(
                id: noteId, outputPath: harness.writeHarness.rootURL.path + "/out.pdf", overwrite: false
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.createMarkdown(title: "MD", body: "## Heading", folder: nil, account: "work")
        }
        #expect(harness.controller.runCount == 0)
    }

    @Test("S-16b: Non-0600 manifest permissions and removed Shortcut UUIDs fail closed with notes_shortcut_invalid")
    func invalidManifestModeAndMissingUUIDFailClosed() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: harness.manifestURL.path)
        await expectNotesSmithError("notes_shortcut_invalid", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.append(
                id: noteId, text: "Blocked", markdown: false, section: nil, prepend: false, ifRevision: nil
            )
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: harness.manifestURL.path)
        harness.controller.installed = []
        await expectNotesSmithError("notes_shortcut_invalid", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(id: noteId, pinned: true, ifRevision: nil)
        }
    }

    @Test("S-16c: extract.actionsdata drift detection for Markdown appends")
    func probeMarkdownParameterDrift() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }

        let driftedURL = harness.writeHarness.rootURL.appendingPathComponent("drifted.actionsdata")
        try ShortcutsTestHarness.writeFullMetadataFixture(to: driftedURL, omitParameter: "interpretAsMarkdown")
        let driftedBridge = harness.makeBridge(customMetadataURL: driftedURL)

        await expectNotesSmithError("notes_intent_unavailable", exit: .permissionOrGuardBlocked) {
            _ = try await driftedBridge.append(
                id: NotesWriteCoordinatorUnitTests.richNoteUUID, text: "**bold**", markdown: true, section: nil,
                prepend: false, ifRevision: nil
            )
        }

    }

    @Test("S-16d: Owner-only shortcuts install and uninstall refuse Scope Tokens, non-TTY install, and sign failure")
    func shortcutsInstallAndUninstallEnforceOwnerTTYAndSigning() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: false)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let scopedRule = ScopeDomainRule(level: "rw", accounts: ["work"])

        await expectNotesSmithError("scope_denied", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.install(callerInteractiveTTY: true, scopeRule: scopedRule)
        }
        await expectNotesSmithError("scope_denied", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.uninstall(scopeRule: scopedRule)
        }
        await expectNotesSmithError("interactive_tty_required", exit: .usageError) {
            _ = try await bridge.install(callerInteractiveTTY: false, scopeRule: nil)
        }

        harness.controller.shouldFailSigning = true
        await expectNotesSmithError("notes_shortcut_sign_failed", exit: .runtimeOrUncertainFailure, retrySafe: true) {
            _ = try await bridge.install(callerInteractiveTTY: true, scopeRule: nil, pollTimeoutMilliseconds: 200)
        }

        harness.controller.shouldFailSigning = false
        let newUUID = "A1B2C3D4-E5F6-4711-8222-334455667788"
        harness.controller.onOpenForImport = { [weak controller = harness.controller] in
            controller?.installed = [
                InstalledShortcutInfo(name: NotesShortcutsManifest.shortcutName, uuid: newUUID)
            ]
        }
        let installed = try await bridge.install(
            callerInteractiveTTY: true, scopeRule: nil, pollTimeoutMilliseconds: 500
        )
        #expect(installed.installed == true)
        #expect(installed.shortcutUUID == newUUID)
        let attrs = try FileManager.default.attributesOfItem(atPath: harness.manifestURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        #expect((mode & 0o777) == 0o600)

        let status = await bridge.status()
        #expect(status.installed == true && status.manifestValid == true)
        #expect(status.shortcutUUID == newUUID && !status.availableActions.isEmpty)

        let uninstalled = try await bridge.uninstall(scopeRule: nil)
        #expect(uninstalled.removedManifest == true && uninstalled.shortcutUUID == newUUID)
        #expect(!FileManager.default.fileExists(atPath: harness.manifestURL.path))
    }

    @Test("S-16e: DomainDescriptor writeLaneWaitMilliseconds covers Shortcut deadline and readback in PermissionHost")
    func writeLaneWaitMillisecondsCoversShortcutAndReadbackBudget() async throws {
        let descriptor = CobbleNotesDomain.descriptor
        let laneWait = try #require(descriptor.writeLaneWaitMilliseconds)
        let minimumBudget = NotesShortcutsBridge.defaultShortcutDeadlineMilliseconds
            + NotesShortcutsBridge.defaultReadbackTimeoutMilliseconds
        #expect(laneWait >= minimumBudget)

        let shortId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let home = URL(fileURLWithPath: "/tmp/cbl-lane-\(shortId)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let customNotes = DomainDescriptor(
            id: "notes", writeLane: "notes", writeLaneWaitMilliseconds: 1_500, allowDirect: false
        )
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        let server = PermissionHostServer(
            paths: paths,
            registry: DomainRegistry(descriptors: [customNotes]),
            buildCommit: "test-commit",
            busyWaitMilliseconds: 30
        ) { req, _ in
            if req.arguments.contains("slow") {
                try await Task.sleep(for: .milliseconds(140))
            }
            return PermissionHostWireResponse(exitCode: 0, stdout: Data("{\"ok\":true}".utf8))
        }
        try server.start()
        defer { Task { await server.stop() } }

        let client = PermissionHostClient(paths: paths, buildCommit: "test-commit")
        let firstTask = Task {
            try await client.sendOneShot(PermissionHostWireRequest(
                kind: .oneShot, lane: .serializedWrite(domain: "notes"),
                buildCommit: "test-commit", callerCwd: home.path, callerInteractiveTTY: false,
                arguments: ["notes", "slow"]
            ))
        }
        try await Task.sleep(for: .milliseconds(20))
        let second = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite(domain: "notes"),
            buildCommit: "test-commit", callerCwd: home.path, callerInteractiveTTY: false,
            arguments: ["notes", "fast"]
        ))
        let firstReply = try await firstTask.value
        #expect(firstReply.exitCode == 0 && second.exitCode == 0)
    }
}

func expectNotesSmithError(
    _ code: String,
    exit: SmithExitCode,
    retrySafe: Bool? = nil,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        Issue.record("Expected SmithError(\(code)), but operation succeeded")
    } catch let error as SmithError {
        #expect(error.code == code)
        #expect(error.exitCode == exit)
        if let retrySafe {
            #expect(error.retrySafe == retrySafe)
        }
    } catch {
        Issue.record("Expected SmithError(\(code)), got \(error)")
    }
}

extension NotesShortcutsBridgeTests {
    @Test("Table and link actions require native Markdown metadata")
    func tableAndLinkRequireMarkdownMetadata() throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        try ShortcutsTestHarness.writeFullMetadataFixture(to: harness.metadataURL, omitParameter: "interpretAsMarkdown")
        let probe = NotesAppIntentsProbe(metadataURL: harness.metadataURL)
        for operation: NotesRichOperation in [.tableCreate, .linkAdd] {
            let failure = #expect(throws: SmithError.self) { try probe.requireSupport(for: operation) }
            #expect(failure?.code == "notes_intent_unavailable")
            #expect(failure?.message.contains("AppendToNoteLinkAction.interpretAsMarkdown") == true)
        }
        #expect(!probe.inspect().availableActions.contains("SetChecklistItemChecked" + "LinkActionv2"))
    }

    @Test("A v1 manifest is rejected and a missing v2 success marker is uncertain")
    func rejectsOldManifestAndMissingMarker() async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let id = NotesWriteCoordinatorUnitTests.richNoteUUID
        try ShortcutsTestHarness.writeRawManifest(
            to: harness.manifestURL, mode: 0o600, uuid: ShortcutsTestHarness.shortcutUUID, version: 1
        )
        await expectNotesSmithError("notes_shortcut_invalid", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(id: id, pinned: true, ifRevision: nil)
        }
        #expect(harness.controller.runCount == 0)
        try ShortcutsTestHarness.writeRawManifest(
            to: harness.manifestURL, mode: 0o600, uuid: ShortcutsTestHarness.shortcutUUID
        )
        harness.controller.onRun = { _, _, _, _ in }
        await expectNotesSmithError("uncertain_write", exit: .runtimeOrUncertainFailure, retrySafe: false) {
            _ = try await bridge.setPinned(id: id, pinned: true, ifRevision: nil)
        }
        await expectNotesSmithError("uncertain_write", exit: .runtimeOrUncertainFailure, retrySafe: false) {
            _ = try await bridge.createMarkdown(title: "New plan", body: "Body", folder: nil, account: "work")
        }
        #expect(harness.controller.runCount == 2)
    }

    @Test("Cold Markdown create dispatches directly and reports the folder after a transient move miss",
          arguments: [false, true])
    func coldMarkdownCreateAndMoveRetry(expires: Bool) async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        harness.writeHarness.closeStore()
        let bridge = harness.makeBridge(moveRetryTimeoutMilliseconds: expires ? 20 : 450)
        harness.controller.onRun = { request, _, output, _ in
            #expect(harness.writeHarness.store == nil)
            #expect(request["action"] == "create-markdown")
            #expect(request["text"] == "# New plan\n\nBody")
            try harness.writeHarness.reopenStore()
            try harness.publishMarkdownNote()
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: output)
        }
        var moveAttempts = 0
        harness.writeHarness.bridge.onDispatch = {
            moveAttempts += 1
            if moveAttempts == 1 || expires {
                throw NotesBridgeError(appleEventStatus: -1728, message: "Note not indexed yet")
            }
        }
        if expires {
            await expectNotesSmithError("uncertain_write", exit: .runtimeOrUncertainFailure, retrySafe: false) {
                _ = try await bridge.createMarkdown(
                    title: "New plan", body: "Body", folder: "SharedName", account: "work"
                )
            }
        } else {
            let page = try await bridge.createMarkdown(title: "New plan", body: "Body",
                                                       folder: "SharedName", account: "work")
            #expect(page.results.first?.folderId == NotesWriteCoordinatorUnitTests.dupWorkFolderUUID)
            #expect(page.results.first?.folderPath == "SharedName")
        }
        #expect(moveAttempts == 2)
        #expect(NotesShortcutsBridge.requiredWriteLaneWaitMilliseconds == 40_000)
        #expect(CobbleNotesDomain.descriptor.writeLaneWaitMilliseconds == 40_000)
    }

    @Test("Cancelled Shortcut caller finishes Markdown create, rich write, and PDF export",
          arguments: ["create-markdown", "set-pinned", "export-pdf"])
    func shortcutDispatchSurvivesCallerCancellation(action: String) async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        let bridge = harness.makeBridge()
        let cancellation = NotesDispatchCancellation()
        harness.controller.onRun = { request, _, output, _ in
            #expect(request["action"] == action)
            try cancellation.cancelCallerDuringDispatch()
            switch action {
            case "create-markdown":
                try harness.publishMarkdownNote()
            case "set-pinned":
                try store.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZISPINNED = 1 WHERE Z_PK = 111;")
            default:
                try Data("%PDF-1.7".utf8).write(to: output)
                return
            }
            try Data("COBBLE_NOTES_BRIDGE_V2_OK".utf8).write(to: output)
        }
        let id = NotesWriteCoordinatorUnitTests.richNoteUUID
        let output = harness.writeHarness.rootURL.appendingPathComponent("proof.pdf")
        let caller = Task {
            switch action {
            case "create-markdown":
                let page = try await bridge.createMarkdown(
                    title: "New plan", body: "Body", folder: nil, account: "work"
                )
                return page.results.first?.id == NotesWriteCoordinatorUnitTests.createdNoteUUID
            case "set-pinned":
                let page = try await bridge.setPinned(id: id, pinned: true, ifRevision: nil)
                return page.results.first?.readbackAttempts == 1
            default:
                let page = try await bridge.exportPDF(id: id, outputPath: output.path, overwrite: false)
                let receipt = try #require(page.results.first)
                let published = try Data(contentsOf: output)
                return receipt.id == id && published == Data("%PDF-1.7".utf8)
            }
        }
        cancellation.cancelOnDispatch(caller)
        #expect(try await caller.value)
        #expect(caller.isCancelled)
    }

    @Test("Same-title legacy-HTML Note fails closed in host-side Shortcut uniqueness check")
    func legacyHTMLSameTitleFailsClosed() async throws {
        let harness = try ShortcutsTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.writeHarness.store)
        try store.exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZTITLE1, ZLEGACYNOTEHTMLSTRING)
        VALUES (199, 12, 1, 'D9000000-0000-4000-8000-000000000099', 1, 10, 'Rich Title', '<div>legacy</div>');
        """)
        let bridge = harness.makeBridge()
        await expectNotesSmithError("notes_shortcut_refused", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(
                id: NotesWriteCoordinatorUnitTests.richNoteUUID, pinned: true, ifRevision: nil
            )
        }
        #expect(harness.controller.runCount == 0)
    }
}
