import CobbleReminders
import Foundation

/// In-memory ReminderKit schedule values for comparison tests. Nothing here opens a Reminders store.
enum ScheduleFixture {
    struct MissingClass: Error { let name: String }

    static let moment = Date(timeIntervalSinceReferenceDate: 800_000_000)

    static func make(_ className: String, _ values: [String: Any] = [:]) throws -> NSObject {
        _ = RemindersRuntimeBridge.probeHealth()
        guard let type = NSClassFromString(className) as? NSObject.Type else { throw MissingClass(name: className) }
        let object = type.init()
        for (key, value) in values { object.setValue(value, forKey: key) }
        return object
    }

    static func storage(rules: [NSObject] = [], alarms: [NSObject] = []) -> ScheduleStorageFixture {
        let storage = ScheduleStorageFixture()
        storage.recurrenceRules = rules as NSArray
        storage.alarms = alarms as NSArray
        return storage
    }

    static func storage(rules: [RuleSpec] = [], alarms: [AlarmSpec] = []) throws -> ScheduleStorageFixture {
        storage(rules: try rules.map { try $0.build() }, alarms: try alarms.map { try $0.build() })
    }
}

/// Stands in for the private Reminder storage, which exposes both collections as arrays.
final class ScheduleStorageFixture: NSObject {
    @objc var recurrenceRules: NSArray?
    @objc var alarms: NSArray?
}

struct RuleSpec: Sendable {
    enum End: Sendable { case date(Date), count(Int) }

    var frequency = 1
    var interval = 1
    var firstDay = 0
    /// Pairs of weekday and week number, where week number zero means every week.
    var weekdays: [[Int]] = []
    var monthDays: [Int] = []
    var months: [Int] = []
    var weeks: [Int] = []
    var yearDays: [Int] = []
    var positions: [Int] = []
    var end: End?

    func with<Value>(_ field: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
        var copy = self
        copy[keyPath: field] = value
        return copy
    }

    func build() throws -> NSObject {
        var values: [String: Any] = [
            "objectID": NSUUID(), "reminderID": NSUUID(), "accountID": NSUUID(),
            "frequency": frequency, "interval": interval, "firstDayOfTheWeek": firstDay,
            "daysOfTheMonth": monthDays, "monthsOfTheYear": months, "weeksOfTheYear": weeks,
            "daysOfTheYear": yearDays, "setPositions": positions
        ]
        values["daysOfTheWeek"] = try weekdays.map {
            try ScheduleFixture.make("REMRecurrenceDayOfWeek", ["dayOfTheWeek": $0[0], "weekNumber": $0[1]])
        }
        switch end {
        case .date(let date): values["recurrenceEnd"] = try ScheduleFixture.make("REMRecurrenceEnd", ["endDate": date])
        case .count(let count):
            values["recurrenceEnd"] = try ScheduleFixture.make("REMRecurrenceEnd", ["occurrenceCount": count])
        case nil: break
        }
        return try ScheduleFixture.make("REMRecurrenceRule", values)
    }
}

struct PlaceSpec: Sendable {
    var title = "Harbour Studio"
    var latitude = 40.5
    var longitude = -73.25
    var radius = 150.0
    var proximity = 1
}

struct AlarmSpec: Sendable {
    enum Trigger: Sendable {
        case date(DateComponents)
        case offset(TimeInterval)
        case place(PlaceSpec)
        case vehicle(Int)
        case contact(phones: [String], emails: [String])
        case earlyReminder(unit: Int, count: Int)
    }

    var trigger: Trigger
    var acknowledged: Date?
    var uid = UUID().uuidString
    var snoozeOf: String?

    init(_ trigger: Trigger, acknowledged: Date? = nil, uid: String = UUID().uuidString, snoozeOf: String? = nil) {
        self.trigger = trigger
        self.acknowledged = acknowledged
        self.uid = uid
        self.snoozeOf = snoozeOf
    }

    static func at(hour: Int, minute: Int = 0) -> Trigger {
        .date(DateComponents(year: 2027, month: 3, day: 14, hour: hour, minute: minute))
    }

    func build() throws -> NSObject {
        var values: [String: Any] = ["trigger": try buildTrigger(), "alarmUID": uid, "objectID": NSUUID()]
        values["acknowledgedDate"] = acknowledged
        values["originalAlarmUID"] = snoozeOf
        return try ScheduleFixture.make("REMAlarm", values)
    }

    private func buildTrigger() throws -> NSObject {
        switch trigger {
        case .date(let components):
            return try ScheduleFixture.make("REMAlarmDateTrigger", ["dateComponents": components])
        case .offset(let seconds):
            return try ScheduleFixture.make("REMAlarmTimeIntervalTrigger", ["timeInterval": seconds])
        case .place(let place):
            let location = try ScheduleFixture.make("REMStructuredLocation", [
                "locationUID": UUID().uuidString, "title": place.title, "latitude": place.latitude,
                "longitude": place.longitude, "radius": place.radius
            ])
            return try ScheduleFixture.make(
                "REMAlarmLocationTrigger", ["structuredLocation": location, "proximity": place.proximity])
        case .vehicle(let event):
            return try ScheduleFixture.make("REMAlarmVehicleTrigger", ["event": event])
        case .contact(let phones, let emails):
            let contact = try ScheduleFixture.make("REMContactRepresentation", ["phones": phones, "emails": emails])
            return try ScheduleFixture.make("REMAlarmContactTrigger", ["contactRepresentation": contact])
        case .earlyReminder(let unit, let count):
            let delta = try ScheduleFixture.make("REMDueDateDeltaInterval", ["unit": unit, "count": count])
            return try ScheduleFixture.make("REMAlarmDueDateDeltaAlertTrigger", ["dueDateDelta": delta])
        }
    }
}

/// Mirrors every recurrence property under a class the comparison has never seen.
final class UnknownRuleFixture: NSObject {
    @objc let frequency = 1
    @objc let interval = 1
    @objc let firstDayOfTheWeek = 0
    @objc let daysOfTheWeek: NSArray? = nil
    @objc let daysOfTheMonth: NSArray? = nil
    @objc let monthsOfTheYear: NSArray? = nil
    @objc let weeksOfTheYear: NSArray? = nil
    @objc let daysOfTheYear: NSArray? = nil
    @objc let setPositions: NSArray? = nil
    @objc let recurrenceEnd: NSObject? = nil
}

/// Mirrors the date trigger under a class the comparison has never seen.
final class UnknownTriggerFixture: NSObject {
    @objc let dateComponents = NSDateComponents()
}

/// A storage whose alarm collection raises while it is being read.
final class RaisingStorageFixture: NSObject {
    @objc let recurrenceRules: NSArray? = []
    @objc var alarms: NSArray? {
        NSException(name: .internalInconsistencyException, reason: "Injected unreadable alarms").raise()
        return nil
    }
}
