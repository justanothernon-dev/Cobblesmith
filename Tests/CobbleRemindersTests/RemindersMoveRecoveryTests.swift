import CReminderKit
import Foundation
import SmithCore
import Testing
@testable import CobbleReminders

@Suite("Recovery guidance on uncertain clone-and-delete moves")
struct RemindersMoveRecoveryTests {
    private static let parent = "AAAAAAAA-0000-4000-8000-000000000020"
    private static let clone = "DDDDDDDD-0000-4000-8000-000000000099"

    @Test("An uncertain source cleanup suggests reading the destination, never deleting the source")
    func uncertainSourceCleanupSuggestsReadingTheDestination() async throws {
        let publicStore = FakePublicRemindersStore()
        publicStore.failDeleteId = Self.parent
        let service = RemindersWriteService(publicStore: publicStore, privateStore: FakePrivateRemindersStore())

        let output = try await service.move(ReminderMoveRequest(targetId: Self.parent, toList: "Errands"))

        let receipt = try #require(output.results.first)
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false)
        #expect(receipt.id == Self.clone && receipt.previousId == Self.parent)
        #expect(receipt.committedFields == ["clone"] && receipt.failedFields == ["source_cleanup"])
        #expect(receipt.nextCommand == "cobble reminders get \(Self.clone)")
    }

    @Test("A cloned tree that fails schedule verification keeps its source and reports both identifiers")
    func failedScheduleVerificationKeepsTheSource() async throws {
        // The parent matches. One Subtask came back with a different alarm, so the whole clone is unverified.
        let subtask = try ScheduleFixture.storage(alarms: [AlarmSpec(.offset(-900))])
        let drifted = try ScheduleFixture.storage(alarms: [AlarmSpec(.offset(-600))])
        let mismatch = try #require(throws: (any Error).self) {
            try CRKReminderBridge.verifyClonedSchedule(drifted, matchesSource: subtask)
        }
        let publicStore = FakePublicRemindersStore()
        let privateStore = FakePrivateRemindersStore()
        privateStore.failClone = NativeUncertainWrite(
            id: Self.clone, failure: RemindersRuntimeBridge.translateError(mismatch))
        let service = RemindersWriteService(publicStore: publicStore, privateStore: privateStore)

        let output = try await service.move(ReminderMoveRequest(targetId: Self.parent, toList: "Errands"))

        let receipt = try #require(output.results.first)
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false)
        #expect(receipt.id == Self.clone && receipt.previousId == Self.parent)
        #expect(receipt.committedFields.isEmpty && receipt.failedFields == ["clone"])
        #expect(receipt.error?.code == "verification_mismatch")
        #expect(receipt.nextCommand == "cobble reminders get \(Self.clone)")
        #expect(publicStore.items[Self.parent] != nil)
    }
}
