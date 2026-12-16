@testable import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Slice 3 ScriptingBridge Write Coordinator, Guards, and Write Lane Unit Tests")
struct NotesWriteCoordinatorUnitTests {
    static let workAcctUUID = "A1000000-0000-4000-8000-000000000001"
    static let personalAcctUUID = "A2000000-0000-4000-8000-000000000002"
    static let engFolderUUID = "F1000000-0000-4000-8000-000000000001"
    static let trashFolderUUID = "F1000000-0000-4000-8000-000000000099"
    static let dupWorkFolderUUID = "F2000000-0000-4000-8000-000000000001"
    static let dupPersonalFolderUUID = "F2000000-0000-4000-8000-000000000002"
    static let plainNoteUUID = "B1000000-0000-4000-8000-000000000010"
    static let richNoteUUID = "B1000000-0000-4000-8000-000000000011"
    static let sharedNoteUUID = "B1000000-0000-4000-8000-000000000012"
    static let lockedNoteUUID = "B1000000-0000-4000-8000-000000000013"
    static let trashedNoteUUID = "B1000000-0000-4000-8000-000000000014"
    static let createdNoteUUID = "B1000000-0000-4000-8000-000000000150"

    @Test("S-12: Cold create dispatches directly and confirms with WAL readback")
    func coldCreateAndUpdateConfirmWithWALReadback() async throws {
        let harness = try WriteTestHarness(cleanQuitBeforeStart: true)
        defer { harness.cleanup() }

        let createdPage = try await harness.coordinator.create(
            title: " Release  Checklist ", body: "Verify installer", folder: "Engineering", account: "work"
        )
        let created = try #require(createdPage.results.first)
        #expect(created.id == Self.createdNoteUUID)
        #expect(created.coreDataId == "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICNote/p150")
        #expect(created.account == "work")
        #expect(created.folderId == Self.engFolderUUID)
        #expect(created.engine == "scriptingBridge")
        let initialRev = try #require(created.revision)

        let sentHTML = try #require(harness.bridge.lastCreatedHTML)
        let titleOccurrences = sentHTML.components(separatedBy: "Release  Checklist").count - 1
        #expect(titleOccurrences == 1)
        #expect(sentHTML.contains("Verify installer"))

        let updatedPage = try await harness.coordinator.update(
            id: Self.createdNoteUUID, title: nil, body: "Verify installer and schemas", ifRevision: initialRev
        )
        let updated = try #require(updatedPage.results.first)
        #expect(updated.id == Self.createdNoteUUID)
        #expect(updated.revision != nil && updated.revision != initialRev)
    }

    @Test("S-13: Refuses basic update on rich Notes and refuses all writes on shared or locked Notes")
    func refusesRichUpdateAndSharedOrLockedMutations() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }

        await assertAsyncSmithError("rich_content_protected", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                id: Self.richNoteUUID, title: "Rename only", body: nil, ifRevision: nil
            )
        }
        await assertAsyncSmithError("rich_content_protected", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                id: Self.richNoteUUID, title: nil, body: "Overwrite rich body", ifRevision: nil
            )
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                id: Self.sharedNoteUUID, title: nil, body: "Shared edit", ifRevision: nil
            )
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.move(
                id: Self.sharedNoteUUID, folder: Self.engFolderUUID, account: nil
            )
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.trash(id: Self.sharedNoteUUID, ifRevision: nil)
        }
        await assertAsyncSmithError("note_locked", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                id: Self.lockedNoteUUID, title: nil, body: "Secret", ifRevision: nil
            )
        }
        #expect(harness.bridge.callCount == 0)
    }

    @Test("S-14: Enforces --if-revision, double-trash guard, ambiguous folder refusal, -1743 mapping")
    func enforcesRevisionDoubleTrashAmbiguityAndAutomation() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }

        await assertAsyncSmithError("revision_conflict", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                id: Self.plainNoteUUID, title: nil, body: "Stale", ifRevision: "0:0:0:stale"
            )
        }
        await assertAsyncSmithError("note_already_trashed", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.trash(id: Self.trashedNoteUUID, ifRevision: nil)
        }
        await assertAsyncSmithError("ambiguous_target", exit: .ambiguousTarget) {
            _ = try await harness.coordinator.create(
                title: "Ambiguous", body: "Body", folder: "SharedName", account: nil
            )
        }
        #expect(harness.bridge.callCount == 0)

        harness.bridge.forcedError = NotesBridgeError(appleEventStatus: -1743, message: "Not authorized to send events")
        do {
            _ = try await harness.coordinator.trash(id: Self.plainNoteUUID, ifRevision: nil)
            Issue.record("Expected Automation denial error")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }

    @Test("S-15: Post-dispatch -1712 timeout yields exit 5 retrySafe false")
    func postDispatchTimeoutIsUncertain() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        harness.bridge.forcedError = NotesBridgeError(appleEventStatus: -1712, message: "AppleEvent timed out")

        do {
            _ = try await harness.coordinator.update(
                id: Self.plainNoteUUID, title: nil, body: "Timed out", ifRevision: nil
            )
            Issue.record("Expected exit 5 Uncertain Write")
        } catch let error as SmithError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)
        }

    }

    @Test("S-18: Interactive authorize launches Notes.app hidden and prompts Automation when undecided")
    func interactiveAuthorizeLaunchesHiddenAndPromptsWhenUndecided() async throws {
        let launcher = MockNotesAppLauncher()
        let descriptor = CobbleNotesDomain.makeDescriptor(
            launchHiddenForAuthorization: launcher.launchHiddenForAuthorization
        )
        let authorize = try #require(descriptor.authorizePermissions)

        let undecidedEnv = MockNotesAppLauncher.makeAutomationEnv(initial: .onDemand, afterPrompt: .granted)
        let outcomes = try await authorize(.permissionHost, undecidedEnv)
        #expect(launcher.authLaunchCalls == 1)
        #expect(undecidedEnv.requestCallCount(for: "notesAutomation") == 1)
        #expect(outcomes == [DomainAuthorizeOutcome(promptedKey: "notesAutomation", wasPrompted: true)])

        let grantedEnv = MockNotesAppLauncher.makeAutomationEnv(initial: .granted, afterPrompt: .granted)
        let secondOutcomes = try await authorize(.permissionHost, grantedEnv)
        #expect(grantedEnv.requestCallCount(for: "notesAutomation") == 0)
        #expect(secondOutcomes == [DomainAuthorizeOutcome(promptedKey: "notesAutomation", wasPrompted: false)])
    }
}

extension NotesWriteCoordinatorUnitTests {
    @Test("Shared folders refuse rename and trash before dispatch")
    func sharedFolderRefusesWrites() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let store = try #require(harness.store)
        try store.exec("UPDATE ZICCLOUDSYNCINGOBJECT SET ZSERVERSHAREDATA = X'01' WHERE Z_PK = 12;")
        await assertAsyncSmithError("folder_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.renameFolder(target: "SharedName", name: "Renamed", account: "work")
        }
        await assertAsyncSmithError("folder_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.trashFolder(target: "SharedName", account: "work")
        }
        #expect(harness.bridge.callCount == 0)
    }

    @Test("Rename and title update confirm normalized whitespace and preserve account selection")
    func normalizedUpdateAndAccountScopedFolderWrites() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let renamed = try await harness.coordinator.renameFolder(
            target: "SharedName", name: "Release\t  Plans ", account: "personal"
        )
        #expect(renamed.results.first?.id == Self.dupPersonalFolderUUID)
        #expect(renamed.results.first?.name == "Release Plans")
        #expect(renamed.results.first?.account == "personal")
        // The receipt action names the folder update verb.
        #expect(renamed.results.first?.action == "folder.update")
        let trashed = try await harness.coordinator.trashFolder(target: "Release Plans", account: "personal")
        #expect(trashed.results.first?.id == Self.dupPersonalFolderUUID)
        #expect(trashed.results.first?.trashed == true)
        let updated = try await harness.coordinator.update(id: Self.plainNoteUUID, title: "Next\t  Steps ",
                                                          body: nil, ifRevision: nil)
        #expect(updated.results.first?.title == "Next Steps")
    }

    @Test("Folder create, move, and trash confirm on the basic mutation seam")
    func folderCreateMoveAndTrashConfirm() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let folderPage = try await harness.coordinator.createFolder(
            name: "Archive", parent: "Engineering", account: "work"
        )
        let folder = try #require(folderPage.results.first)
        #expect(folder.folderId == Self.engFolderUUID)
        #expect(folder.folderPath == "Engineering/Archive")
        let moved = try await harness.coordinator.move(id: Self.plainNoteUUID, folder: folder.id,
                                                       account: "work")
        #expect(moved.results.first?.folderId == folder.id)
        let trashed = try await harness.coordinator.trash(id: Self.plainNoteUUID, ifRevision: nil)
        #expect(trashed.results.first?.trashed == true)
        #expect(harness.bridge.callCount == 3)
    }

    @Test("Cancellation while Apple Events are in flight still allows dispatch and readback")
    func cancellationShieldsAppleEventAndReadback() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        let coordinator = harness.coordinator
        let cancellation = NotesDispatchCancellation()
        harness.bridge.onDispatch = { try cancellation.cancelCallerDuringDispatch() }
        let caller = Task {
            try await coordinator.create(title: "New title", body: "Body", folder: "Engineering", account: "work")
        }
        cancellation.cancelOnDispatch(caller)
        let receipt = try await caller.value
        #expect(caller.isCancelled)
        #expect(receipt.results.first?.id == Self.createdNoteUUID)
    }
}
