import CobbleReminders
import Testing

struct RemindersRecurringCompletionEdgeTests {
    private typealias Store = FakeRemindersStore

    @Test(arguments: [false, true])
    func recurringCompletionUsesOneMutationAndDiffsRolloverOrTerminalReadback(terminal: Bool) async throws {
        let store = Store()
        let id = Store.task
        let beforeDue = "2026-12-01T16:00:00Z"
        let beforeStart = "2026-12-01T15:00:00Z"
        let afterDue = terminal ? beforeDue : "2026-12-08T16:00:00Z"
        let afterStart = terminal ? beforeStart : "2026-12-08T15:00:00Z"
        let recurrence = ReminderRecurrenceRecord(frequency: "weekly", count: 2)
        store.items[id] = .init(
            id: id, title: "Weekly", listId: Store.studio, listTitle: "Studio Ops",
            dueDate: beforeDue, startDate: beforeStart, recurrence: recurrence
        )
        store.readback = .init(
            id: id, title: "Weekly", listId: Store.studio, listTitle: "Studio Ops", completed: terminal,
            completionDate: terminal ? beforeDue : nil, dueDate: afterDue, startDate: afterStart, recurrence: recurrence
        )

        let completed = try await writeService(store).setCompleted(targets: [id], completed: true)
        #expect(store.mutations.map(\.completed) == [true])
        let receipt = try #require(completed.results.first)
        #expect(receipt.id == id && receipt.status == "verified" && receipt.reminder == store.readback)
        if terminal {
            #expect(receipt.changes?.contains(.init(field: "completed", before: "false", after: "true")) == true)
            #expect(receipt.reminder?.completionDate == beforeDue)
            #expect(receipt.recurringAdvanced == nil && receipt.nextDueDate == nil)
        } else {
            // The same ID stayed open at its next occurrence: the receipt says so explicitly.
            #expect(receipt.recurringAdvanced == true)
            #expect(receipt.previousDueDate == beforeDue && receipt.nextDueDate == afterDue)
            #expect(receipt.changes?.contains(.init(field: "due", before: beforeDue, after: afterDue)) == true)
            #expect(receipt.changes?.contains(.init(field: "start", before: beforeStart, after: afterStart)) == true)
            #expect(receipt.reminder?.completed != true)
        }
    }

    @Test func reopenDiffsTrueToFalse() async throws {
        let store = Store()
        let output = try await writeService(store).setCompleted(targets: [Store.twin], completed: false)
        #expect(store.mutations.map(\.completed) == [false])
        let completed = ReminderFieldChange(field: "completed", before: "true", after: "false")
        #expect(output.results.first?.changes?.contains(completed) == true)
        #expect(output.results.first?.reminder?.completed != true)
        #expect(output.results.first?.action == "reopen" && output.results.first?.recurringAdvanced == nil)
    }
}
