import CobbleNotes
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
    static let smokeFolderUUID = "F9000000-0000-4000-8000-000000000001"
    static let plainNoteUUID = "B1000000-0000-4000-8000-000000000010"
    static let richNoteUUID = "B1000000-0000-4000-8000-000000000011"
    static let sharedNoteUUID = "B1000000-0000-4000-8000-000000000012"
    static let lockedNoteUUID = "B1000000-0000-4000-8000-000000000013"
    static let trashedNoteUUID = "B1000000-0000-4000-8000-000000000014"
    static let createdNoteUUID = "B1000000-0000-4000-8000-000000000150"

    @Test("S-12: Clean-quit pre-lane hidden launch, create without duplicate title, WAL receipt, update, and dry-run")
    func cleanQuitPreLaneLaunchCreateUpdateAndDryRun() async throws {
        let harness = try WriteTestHarness(cleanQuitBeforeStart: true)
        defer { harness.cleanup() }

        let dryPage = try await harness.coordinator.create(NotesCreateRequest(
            title: "Dry Preview", body: "Not committed", account: "work", folder: "Engineering", dryRun: true
        ))
        #expect(dryPage.outcome.dryRun == true)
        #expect(harness.launcher.ensureReadyCalls == 0)
        #expect(harness.bridge.callCount == 0)

        let createdPage = try await harness.coordinator.create(NotesCreateRequest(
            title: "Release Checklist", body: "Verify installer", account: "work", folder: "Engineering"
        ))
        #expect(harness.launcher.ensureReadyCalls == 1)
        let created = try #require(createdPage.results.first)
        #expect(created.id == Self.createdNoteUUID)
        #expect(created.coreDataId == "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICNote/p150")
        #expect(created.account == "work")
        #expect(created.folderId == Self.engFolderUUID)
        #expect(created.engine == "scriptingBridge")
        let initialRev = try #require(created.revision)

        let sentHTML = try #require(harness.bridge.lastCreatedHTML)
        let titleOccurrences = sentHTML.components(separatedBy: "Release Checklist").count - 1
        #expect(titleOccurrences == 1)
        #expect(sentHTML.contains("Verify installer"))

        let updatedPage = try await harness.coordinator.update(NotesUpdateRequest(
            id: Self.createdNoteUUID,
            body: "Verify installer and schemas",
            ifRevision: initialRev
        ))
        let updated = try #require(updatedPage.results.first)
        #expect(updated.id == Self.createdNoteUUID)
        #expect(updated.revision != nil && updated.revision != initialRev)
    }

    @Test("S-13: Refuses basic update on rich Notes and refuses all writes on shared or locked Notes")
    func refusesRichUpdateAndSharedOrLockedMutations() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }

        await assertAsyncSmithError("rich_content_protected", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(NotesUpdateRequest(id: Self.richNoteUUID, body: "Overwrite"))
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(NotesUpdateRequest(id: Self.sharedNoteUUID, body: "Shared edit"))
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.move(
                NotesMoveRequest(id: Self.sharedNoteUUID, folder: Self.engFolderUUID)
            )
        }
        await assertAsyncSmithError("note_shared", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.trash(NotesTrashRequest(id: Self.sharedNoteUUID))
        }
        await assertAsyncSmithError("note_locked", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(NotesUpdateRequest(id: Self.lockedNoteUUID, body: "Secret"))
        }
        #expect(harness.bridge.callCount == 0)
    }

    @Test("S-14: Enforces --if-revision, double-trash guard, ambiguous folder refusal, -1743 mapping, and smoke reaper")
    func enforcesRevisionDoubleTrashAmbiguityAutomationAndSmokeReaper() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }

        await assertAsyncSmithError("revision_conflict", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.update(
                NotesUpdateRequest(id: Self.plainNoteUUID, body: "Stale", ifRevision: "0:0:0:stale")
            )
        }
        await assertAsyncSmithError("note_already_trashed", exit: .permissionOrGuardBlocked) {
            _ = try await harness.coordinator.trash(NotesTrashRequest(id: Self.trashedNoteUUID))
        }
        await assertAsyncSmithError("ambiguous_target", exit: .ambiguousTarget) {
            _ = try await harness.coordinator.create(
                NotesCreateRequest(title: "Ambiguous", body: "Body", folder: "SharedName")
            )
        }
        #expect(harness.bridge.callCount == 0)

        #expect(throws: SmithError.self) {
            try NotesSmokeReaper.validateSmokeName("Engineering")
        }
        try NotesSmokeReaper.validateSmokeName("cobble-ci-smoke-run1")
        let reaper = NotesSmokeReaper()
        let reaped = try await reaper.reapOrphanedSmokeFolders(using: harness.coordinator)
        #expect(reaped == [Self.smokeFolderUUID])
        let remaining = try await reaper.reapOrphanedSmokeFolders(using: harness.coordinator)
        #expect(remaining.isEmpty)

        harness.bridge.forcedError = NotesBridgeError(appleEventStatus: -1743, message: "Not authorized to send events")
        do {
            _ = try await harness.coordinator.trash(NotesTrashRequest(id: Self.plainNoteUUID))
            Issue.record("Expected Automation denial error")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }

    @Test("S-15: Post-dispatch -1712 timeout yields exit 5 retrySafe false and Write Lane shields Task.cancel()")
    func postDispatchTimeoutUncertainWriteAndCancellationShielding() async throws {
        let harness = try WriteTestHarness()
        defer { harness.cleanup() }
        harness.bridge.forcedError = NotesBridgeError(appleEventStatus: -1712, message: "AppleEvent timed out")

        do {
            _ = try await harness.coordinator.update(NotesUpdateRequest(id: Self.plainNoteUUID, body: "Timed out"))
            Issue.record("Expected exit 5 Uncertain Write")
        } catch let error as SmithError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)
        }

        let executor = NotesSerialExecutor()
        let tracker = ExecutionOrderTracker()
        let gate = AsyncGate()

        let firstTask = Task {
            try await executor.runUncancelled {
                tracker.record("first-entered")
                await gate.wait()
                tracker.record("first-finished")
                return "done-1"
            }
        }
        try await tracker.waitUntilContains("first-entered")
        firstTask.cancel()

        let secondTask = Task {
            try await executor.runUncancelled {
                tracker.record("second-entered")
                return "done-2"
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!tracker.events.contains("second-entered"))

        gate.open()
        _ = try? await firstTask.value
        let secondValue = try await secondTask.value
        #expect(secondValue == "done-2")
        #expect(tracker.events == ["first-entered", "first-finished", "second-entered"])
    }

    @Test("S-18: Interactive authorize launches Notes.app hidden and prompts Automation when undecided")
    func interactiveAuthorizeLaunchesHiddenAndPromptsWhenUndecided() async throws {
        let launcher = MockNotesAppLauncher()
        let descriptor = CobbleNotesDomain.makeDescriptor(launcher: launcher)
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
