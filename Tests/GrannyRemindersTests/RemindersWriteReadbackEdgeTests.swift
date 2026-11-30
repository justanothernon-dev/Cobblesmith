import CReminderKit
import Foundation
import GrannyCore
@testable import GrannyReminders
import Testing

@Suite("Reminders post-save readback specificity and Uncertain Write completeness")
struct RemindersWriteReadbackEdgeTests {
    private static let scheduled = "AAAAAAAA-0000-4000-8000-000000000010"

    private static func geofence(radius: Double? = 150, title: String? = "Depot") -> ReminderAlarmRecord {
        ReminderAlarmRecord(
            kind: "location", locationTitle: title, latitude: 40.7484, longitude: -73.9857,
            radiusMeters: radius, proximity: "arriving"
        )
    }

    @Test("Geofence readback compares the requested radius and title, not only coordinates and proximity")
    func geofenceReadbackChecksRadiusAndTitle() {
        let wanted = Self.geofence()
        #expect(ReminderReadbackMatching.alarm(wanted, actual: Self.geofence()))
        #expect(!ReminderReadbackMatching.alarm(wanted, actual: Self.geofence(radius: 150.4)))
        #expect(!ReminderReadbackMatching.alarm(wanted, actual: Self.geofence(radius: 100)))
        #expect(!ReminderReadbackMatching.alarm(wanted, actual: Self.geofence(title: "Location")))
        #expect(!ReminderReadbackMatching.alarm(wanted, actual: Self.geofence(radius: nil)))
        let unspecified = Self.geofence(radius: nil, title: nil)
        #expect(ReminderReadbackMatching.alarm(unspecified, actual: Self.geofence(radius: 100, title: "Location")))
    }

    @Test("List color readback fails when a requested color did not persist")
    func listColorReadbackChecksRequestedColor() {
        #expect(ReminderReadbackMatching.listColor(requested: nil, savedHex: "#007AFF"))
        #expect(ReminderReadbackMatching.listColor(requested: "red", savedHex: "#FF3B30"))
        #expect(!ReminderReadbackMatching.listColor(requested: "#FF3B30", savedHex: "#FE3B31"))
        #expect(!ReminderReadbackMatching.listColor(requested: "red", savedHex: "#007AFF"))
        #expect(!ReminderReadbackMatching.listColor(requested: "red", savedHex: nil))
    }

    @Test("Only a not-found lookup proves deletion; an ambiguous or failed lookup stays in doubt")
    func deletionProofNeedsNotFound() {
        let missing = GrannyError(code: "reminder_not_found", message: "Gone", exitCode: .notFound)
        let ambiguous = GrannyError(code: "ambiguous_target", message: "Two match", exitCode: .ambiguousTarget)
        #expect(ReminderReadbackMatching.deletionDoubt(notFoundCode: "reminder_not_found") { throw missing } == nil)
        #expect(ReminderReadbackMatching.deletionDoubt(notFoundCode: "reminder_not_found") { throw ambiguous } != nil)
        #expect(ReminderReadbackMatching.deletionDoubt(notFoundCode: "list_not_found") { throw missing } != nil)
        #expect(ReminderReadbackMatching.deletionDoubt(notFoundCode: "reminder_not_found") {} != nil)
    }

    @Test("A failed trigger inspection after an uncertain public update is reported, with empty committedFields kept")
    func failedTriggerInspectionIsReported() async throws {
        let privateStore = SplitIdentityPrivateStore()
        let nativeId = "CCCCCCCC-0000-4000-8000-000000000010"
        privateStore.nativeByAlias[Self.scheduled] = nativeId
        privateStore.detailsHook = { item, call in
            guard call == 1 else {
                throw GrannyError(code: "reminderkit_read_failed", message: "Inspection failed.")
            }
            return ReminderRecord(
                id: nativeId, title: item.title, listId: item.listId, listTitle: item.listTitle,
                dueDate: item.dueDate, earlyReminders: [ReminderEarlyAlertRecord(unit: "day", value: 1, label: "1d")]
            )
        }
        let service = RemindersWriteService(
            publicStore: UnverifiedUpdatePublicStore(base: FakePublicRemindersStore()), privateStore: privateStore
        )
        let output = try await service.update(.init(targetId: Self.scheduled, newTitle: "Renamed"))
        let receipt = try #require(output.results.first)
        #expect(output.exitCode == .runtimeOrUncertainFailure && receipt.status == "uncertain")
        #expect(receipt.id == nativeId)
        #expect(receipt.failedFields == ["title", "trigger_preservation"] && receipt.committedFields.isEmpty)

        let json = try GrannyJSON.encodeToString(
            GrannyEnvelope(meta: output.meta, results: output.results + [.init(action: "update")]),
            preservingFalseFor: ["dryRun", "deleted", "retrySafe"],
            preservingEmptyArraysFor: ["committedFields"]
        )
        #expect(json.components(separatedBy: "\"committedFields\":[]").count == 2)
    }

    @Test("A Reminder without preserved triggers reports only the requested fields, and verified JSON stays compact")
    func triggerFreeReminderReportsOnlyRequestedFields() async throws {
        let privateStore = SplitIdentityPrivateStore()
        privateStore.detailsHook = { _, call in
            guard call > 1 else { return nil }
            throw GrannyError(code: "reminderkit_read_failed", message: "Inspection failed.")
        }
        let uncertain = try await RemindersWriteService(
            publicStore: UnverifiedUpdatePublicStore(base: FakePublicRemindersStore()), privateStore: privateStore
        ).update(.init(targetId: Self.scheduled, newTitle: "Renamed"))
        #expect(uncertain.results.first?.failedFields == ["title"])

        let verified = try await RemindersWriteService(
            publicStore: FakePublicRemindersStore(), privateStore: SplitIdentityPrivateStore()
        ).update(.init(targetId: Self.scheduled, newTitle: "Renamed"))
        #expect(verified.exitCode == .success)
        let json = try GrannyJSON.encodeToString(
            GrannyEnvelope(meta: verified.meta, results: verified.results),
            preservingEmptyArraysFor: ["committedFields"]
        )
        #expect(!json.contains("committedFields"))
    }
}
