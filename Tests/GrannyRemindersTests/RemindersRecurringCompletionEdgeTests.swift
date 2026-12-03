import Foundation
import GrannyCore
@testable import GrannyReminders
import Testing

@Suite("Recurring Reminder completion readback")
struct RemindersRecurringCompletionEdgeTests {
    private let store = LiveEventKitRemindersStore()

    private func occurrence(
        due: String? = nil, start: String? = nil, recurring: Bool = true,
        completed: Bool = false, id: String = "AAAAAAAA-0000-4000-8000-000000000010"
    ) -> ReminderRecord {
        .init(id: id, title: "Rehearsal", listId: "L-1", listTitle: "Tasks", completed: completed,
              dueDate: due, startDate: start, recurrence: recurring ? .init(frequency: "daily") : nil)
    }

    @Test func openRecurringReminderCanAdvanceItsDueDateOrOnlyItsStartDate() throws {
        try store.verifyCompletion(true, before: occurrence(due: "2026-11-30"), saved: occurrence(due: "2026-12-01"))
        try store.verifyCompletion(true, before: occurrence(start: "2026-11-01T01:30:00-04:00"),
                                   saved: occurrence(start: "2026-11-01T01:30:00-05:00"))
    }

    @Test func completionReceiptReportsTheNextOpenOccurrence() async throws {
        let original = occurrence(due: "2026-11-30")
        let next = occurrence(due: "2026-12-01")
        let base = FakePublicRemindersStore()
        base.items = [original.id: original]
        let publicStore = UnverifiedUpdatePublicStore(base: base, completionReadback: next,
                                                     records: [occurrence(due: "2026-11-29")])
        let service = RemindersWriteService(publicStore: publicStore, privateStore: FakePrivateRemindersStore())
        let output = try await service.setCompleted(targets: [original.id], completed: true)
        let receipt = try #require(output.results.first)
        #expect(output.exitCode == .success && receipt.status == "verified")
        #expect(receipt.id == original.id && receipt.reminder?.completed == false)
        #expect(receipt.changes == [.init(field: "due", before: original.dueDate, after: next.dueDate)])
        let json = try GrannyJSON.encode(GrannyEnvelope(meta: output.meta, results: output.results),
                                         preservingFalseFor: RemindersWriteOutput.preservedFalseKeys)
        let envelope = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        let results = try #require(envelope["results"] as? [[String: Any]])
        let reminder = try #require(results.first?["reminder"] as? [String: Any])
        #expect(reminder["completed"] as? Bool == false)
    }

    @Test func unchangedBackwardAndMissingDatesCannotVerifyCompletion() {
        let original = occurrence(due: "2026-11-30")
        for saved in [original, occurrence(due: "2026-11-29"), occurrence()] {
            #expect(throws: GrannyError.self) { try store.verifyCompletion(true, before: original, saved: saved) }
        }
        #expect(throws: GrannyError.self) {
            try store.verifyCompletion(true, before: occurrence(), saved: original)
        }
        #expect(throws: GrannyError.self) {
            try store.verifyCompletion(true, before: occurrence(start: "2026-11-01T05:30:00Z"),
                                       saved: occurrence(start: "2026-11-01T01:30:00-04:00"))
        }
    }

    @Test func onlyCompletionOfTheSameRecurringReminderCanUseRollover() throws {
        let original = occurrence(due: "2026-11-30")
        let next = occurrence(due: "2026-12-01")
        #expect(throws: GrannyError.self) {
            try store.verifyCompletion(true, before: occurrence(due: "2026-11-30", recurring: false), saved: next)
        }
        #expect(throws: GrannyError.self) {
            try store.verifyCompletion(true, before: original, saved: occurrence(due: "2026-12-01", id: "other"))
        }
        #expect(throws: GrannyError.self) {
            try store.verifyCompletion(false, before: original, saved: occurrence(due: "2026-12-01", completed: true))
        }
        try store.verifyCompletion(true, before: original, saved: occurrence(due: "2026-11-30", completed: true))
        try store.verifyCompletion(false, before: occurrence(completed: true), saved: occurrence())
    }
}
