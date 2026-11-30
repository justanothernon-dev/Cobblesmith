import CReminderKit
import Foundation
import GrannyReminders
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
