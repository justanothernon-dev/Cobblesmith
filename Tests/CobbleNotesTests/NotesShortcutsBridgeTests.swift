import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Slice 4 Opt-In macOS 27 Shortcuts Capability and Manifest Guards")
struct NotesShortcutsBridgeTests {
    @Test("S-16a: Missing notes-shortcuts.json refuses rich commands while dry-run previews")
    func missingManifestRefusesRichCommandsAndDryRunPreviews() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: false)
        defer { harness.cleanup() }
        let bridge = harness.makeBridge()
        let noteId = NotesWriteCoordinatorUnitTests.richNoteUUID

        let dry = try await bridge.append(
            NotesAppendRequest(id: noteId, text: "Preview", markdown: true, dryRun: true)
        )
        #expect(dry.outcome.dryRun == true)
        #expect(dry.results.first?.engine == "dryRun")
        #expect(harness.controller.runCount == 0)

        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.append(NotesAppendRequest(id: noteId, text: "Hi"))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(NotesPinRequest(id: noteId, pinned: true))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.attach(NotesAttachRequest(id: noteId, filePath: harness.metadataURL.path))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.checklist(NotesChecklistRequest(id: noteId, addItems: ["One"]))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.createTable(NotesTableCreateRequest(id: noteId, csv: "A,B\n1,2"))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.mutateTags(NotesTagMutationRequest(id: noteId, tags: ["ship"], adding: true))
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.addLink(
                NotesLinkAddRequest(id: noteId, targetNoteId: ShortcutsTestHarness.peerWorkNoteUUID)
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.exportPDF(
                NotesExportPDFRequest(id: noteId, outputPath: harness.writeHarness.rootURL.path + "/out.pdf")
            )
        }
        await expectNotesSmithError("notes_shortcut_not_installed", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.createMarkdown(
                NotesCreateRequest(title: "MD", body: "## Heading", markdown: true, account: "work")
            )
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
            _ = try await bridge.append(NotesAppendRequest(id: noteId, text: "Blocked"))
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: harness.manifestURL.path)
        harness.controller.installed = []
        await expectNotesSmithError("notes_shortcut_invalid", exit: .permissionOrGuardBlocked) {
            _ = try await bridge.setPinned(NotesPinRequest(id: noteId, pinned: true))
        }
    }

    @Test("S-16c: extract.actionsdata drift detection, checklist state guard, and duplicate checklist label refusal")
    func probeDriftChecklistStateAndDuplicateLabelGuards() async throws {
        let harness = try ShortcutsTestHarness(installValidManifest: true)
        defer { harness.cleanup() }

        let driftedURL = harness.writeHarness.rootURL.appendingPathComponent("drifted.actionsdata")
        try ShortcutsTestHarness.writeFullMetadataFixture(to: driftedURL, omitParameter: "interpretAsMarkdown")
        let driftedBridge = harness.makeBridge(customMetadataURL: driftedURL)

        await expectNotesSmithError("notes_intent_unavailable", exit: .permissionOrGuardBlocked) {
            _ = try await driftedBridge.append(
                NotesAppendRequest(id: NotesWriteCoordinatorUnitTests.richNoteUUID, text: "**bold**", markdown: true)
            )
        }

        let defaultBridge = harness.makeBridge(checklistStateSupported: false)
        await expectNotesSmithError("ambiguous_checklist_item", exit: .permissionOrGuardBlocked) {
            _ = try await defaultBridge.checklist(NotesChecklistRequest(
                id: ShortcutsTestHarness.dupChecklistNoteUUID,
                itemTarget: "Repeat item",
                state: .check
            ))
        }
        await expectNotesSmithError("notes_intent_unavailable", exit: .permissionOrGuardBlocked) {
            _ = try await defaultBridge.checklist(NotesChecklistRequest(
                id: NotesWriteCoordinatorUnitTests.richNoteUUID,
                itemTarget: "Existing checklist",
                state: .check
            ))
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
