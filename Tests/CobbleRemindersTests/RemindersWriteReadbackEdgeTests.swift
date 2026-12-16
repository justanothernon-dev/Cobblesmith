import CReminderKit
@testable import CobbleReminders
import Foundation
import SmithCore
import Testing

struct RemindersWriteReadbackEdgeTests {
    @Test func emptyNativeNotesAndZonedStartMapToReceiptValues() throws {
        let native = makeNativeReminder()
        native.setValue("", forKey: "notes")
        let components = DateComponents(
            calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: -18_000),
            year: 2026, month: 12, day: 1, hour: 9, minute: 30
        )
        native.setValue(components as NSDateComponents, forKey: "startDateComponents")
        let record = native.record(listTitle: "Studio Ops", account: "iCloud", parentTitle: nil)
        #expect(record.notes == nil && record.startDate == "2026-12-01T14:30:00Z")
        #expect(record.id == FakeRemindersStore.task)
    }

    @Test func oneUpdatePassesExplicitClearsAndPrivateChangesTogether() async throws {
        let store = FakeRemindersStore()
        let id = FakeRemindersStore.task
        var update = ReminderUpdateRequest(targetId: id)
        update.clearNotes = true
        update.clearDue = true
        update.clearStart = true
        update.priority = "none"
        update.clearAlarms = true
        update.clearRecurrence = true
        update.flagged = false
        update.clearSection = true
        update.clearURLs = true
        update.replaceTags = ["remaining"]
        store.readback = .init(
            id: id, title: "Existing scheduled item", listId: FakeRemindersStore.studio, listTitle: "Studio Ops",
            account: "iCloud", tags: ["remaining"]
        )
        let output = try await writeService(store).update(update)
        #expect(output.results.first?.status == "verified" && output.results.first?.reminder == store.readback)
        #expect(store.mutations.count == 1)
        let native = try #require(store.mutations.first).crk
        #expect(native.clearNotes && native.clearDueDate && native.clearStartDate)
        // Clearing time alarms leaves the location (geofence) alarm alone.
        #expect(native.priority?.intValue == 0 && native.clearAlarms && !native.clearLocation && native.clearRecurrence)
        #expect(native.flaggedState?.boolValue == false && native.clearSection && native.clearAllRichURLs)
        #expect(native.replaceAllTags == ["remaining"] && !native.clearAllTags)
    }

    @Test func acknowledgedSaveWithFailedVerificationIsAnUncertainWrite() async throws {
        let store = FakeRemindersStore()
        let id = FakeRemindersStore.task
        store.mutationError = NativeUncertainWrite(
            id: id, failure: .init(code: "verification_mismatch", message: "Start did not persist.")
        )
        let output = try await writeService(store).update(.init(targetId: id, newTitle: "New title"))
        let receipt = try #require(output.results.first)
        #expect(output.resolvedExitCode.rawValue == 5)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false && receipt.id == id)
        #expect(receipt.error?.code == "verification_mismatch")
        #expect(receipt.failedFields == ["title"] && store.mutations.count == 1)
        #expect(receipt.nextCommand == "cobble reminders get \(id)")
    }

    @Test func bridgeWrapperPreservesNativeUncertainWriteAndMapsMutationID() {
        let id = FakeRemindersStore.task
        let direct = NativeUncertainWrite(id: id, failure: .init(code: "list_not_found", message: "Missing list."))
        do {
            let _: Int = try LiveCRKRemindersStore.runBridgeOperation { throw direct }
            Issue.record("Expected NativeUncertainWrite passthrough")
        } catch let caught as NativeUncertainWrite {
            #expect(caught.id == id && caught.failure.code == "list_not_found")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        let native = NSError(
            domain: CRKErrorDomain, code: CRKError.Code.verificationMismatch.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "Readback failed.", "CRKMutationID": id]
        )
        do {
            let _: Int = try LiveCRKRemindersStore.runBridgeOperation { throw native }
            Issue.record("Expected CRKMutationID to map to NativeUncertainWrite")
        } catch let caught as NativeUncertainWrite {
            #expect(caught.id == id && caught.failure.code == "verification_mismatch")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

func makeNativeReminder() -> CRKReminder {
    let native = CRKReminder()
    native.setValue(FakeRemindersStore.task.lowercased(), forKey: "uuid")
    native.setValue(FakeRemindersStore.studio, forKey: "listUUID")
    native.setValue("Fixture task", forKey: "title")
    for key in ["alarms", "recurrenceRules", "hashtags", "richURLStrings", "messagingHandles"] {
        native.setValue([], forKey: key)
    }
    return native
}
