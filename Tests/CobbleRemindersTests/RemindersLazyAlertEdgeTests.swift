import CReminderKit
import Foundation
import CobbleReminders
import Testing

@Suite("Persisted Early Reminders on fresh ReminderKit records")
struct RemindersLazyAlertEdgeTests {
    @Test func fetchesPersistedDayOffsetOnlyWhenUnfetched() throws {
        _ = RemindersRuntimeBridge.probeHealth()
        let store = AlertStoreFixture()
        let cold = AlertReminderFixture()
        let warm = AlertReminderFixture()
        warm.storage.hasUnfetchedDueDateDeltaAlerts = false
        warm.storage.fetchedDueDateDeltaAlerts = [DayAlertFixture()]
        store.loaded = warm

        let deltas = try CRKReminderBridge.earlyReminderDeltas(for: cold, in: store)
        #expect(deltas == [["unit": 2, "count": -1]])
        #expect(store.fetchedIDs == [cold.remObjectID] && store.includedAlerts)
        #expect(try CRKReminderBridge.earlyReminderDeltas(for: warm, in: store) == deltas)
        #expect(store.fetchedIDs.count == 1)
    }

    @Test func privateCreateUsesTheObjectIDOnTheSavedPublicRecord() async throws {
        let identity = SavedReminderFixture()
        let native = try CRKReminderBridge.nativeUUID(ofSavedEventKitReminder: identity)
        #expect(native == identity.backingObject.remObjectID.uuid.uuidString)
        #expect(throws: (any Error).self) {
            try CRKReminderBridge.nativeUUID(ofSavedEventKitReminder: NSObject())
        }
        let privateStore = SplitIdentityPrivateStore()
        privateStore.failIdentityReadback = true
        let publicStore = UnverifiedUpdatePublicStore(base: FakePublicRemindersStore(), createdNativeId: native)
        let service = RemindersWriteService(publicStore: publicStore, privateStore: privateStore)
        let output = try await service.create(.init(title: "Created", list: "Errands", flagged: false))
        #expect(output.results.first?.status == "verified" && output.results.first?.id == native)
        #expect(privateStore.lastPlan?.reminderId == native)
    }

    @Test func verifiedCreateWithoutBackingRetainsPublicEvidence() async throws {
        let privateStore = SplitIdentityPrivateStore()
        let publicStore = UnverifiedUpdatePublicStore(base: FakePublicRemindersStore(), missingBacking: true)
        let service = RemindersWriteService(publicStore: publicStore, privateStore: privateStore)
        let output = try await service.create(.init(title: "Created", list: "Errands", flagged: true))
        let receipt = try #require(output.results.first)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false && receipt.id == nil)
        #expect(receipt.committedFields.contains("title") && receipt.failedFields == ["flagged"])
        #expect(receipt.nextCommand == "cobble reminders lists" && privateStore.lastPlan == nil)
    }

    @Test func unreadableOrStillUnfetchedAlertsCannotVerifyAnEmptySet() {
        _ = RemindersRuntimeBridge.probeHealth()
        let store = AlertStoreFixture()
        let cold = AlertReminderFixture()
        #expect(throws: (any Error).self) { try CRKReminderBridge.earlyReminderDeltas(for: cold, in: store) }
        store.loaded = cold
        #expect(throws: (any Error).self) { try CRKReminderBridge.earlyReminderDeltas(for: cold, in: store) }
    }
}

private final class AlertReminderFixture: NSObject {
    @objc let remObjectID: NSString = "fixture-reminder"
    @objc let storage = AlertStorageFixture()
    @objc let dueDateDeltaAlertContext = AlertContextFixture()
}

private final class AlertStorageFixture: NSObject {
    @objc var hasUnfetchedDueDateDeltaAlerts = true
    @objc var fetchedDueDateDeltaAlerts: [DayAlertFixture]?
}

private final class AlertContextFixture: NSObject {
    @objc let dueDateDeltaAlerts: [DayAlertFixture]? = nil
    @objc let fetchedCurrentDueDateDeltaAlert: DayAlertFixture? = nil
}

private final class DayAlertFixture: NSObject {
    @objc let dueDateDelta = DayIntervalFixture()
}

private final class DayIntervalFixture: NSObject {
    @objc let unit = 2
    @objc let count = -1
}

private final class AlertStoreFixture: NSObject {
    var loaded: AlertReminderFixture?
    var fetchedIDs: [NSString] = []
    var includedAlerts = false

    @objc(fetchReminderWithObjectID:fetchOptions:error:)
    func fetch(_ id: NSString, options: NSObject) throws -> AlertReminderFixture {
        fetchedIDs.append(id)
        includedAlerts = options.value(forKey: "includeDueDateDeltaAlerts") as? Bool == true
        guard let loaded else { throw NSError(domain: "Fixture", code: 1) }
        return loaded
    }
}

private final class SavedReminderFixture: NSObject {
    @objc let backingObject = SavedReminderBacking()
}

private final class SavedReminderBacking: NSObject {
    @objc let remObjectID = SavedReminderObjectID()
}

private final class SavedReminderObjectID: NSObject {
    @objc let uuid = NSUUID()
}
