import CobbleReminders
import Foundation
import SmithCore
import Testing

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
        #expect(output.exitCode == .runtimeOrUncertainFailure)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false)
        #expect(receipt.id == Self.clone && receipt.previousId == Self.parent)
        #expect(receipt.committedFields == ["clone"] && receipt.failedFields == ["source_cleanup"])
        #expect(receipt.nextCommand == "cobble reminders get \(Self.clone)")
    }
}
