import EventKit
import Foundation
import GrannyCore

/// Parsed date/time value produced in Phase 0 for `--due`, `--start`, and `--alarm`.
public struct ParsedReminderDate: Sendable, Equatable {
    public let date: Date
    public let components: DateComponents
    public let isAllDay: Bool
    public let formatted: String
    public let weekday: String

    public init(date: Date, components: DateComponents, isAllDay: Bool, formatted: String, weekday: String) {
        self.date = date
        self.components = components
        self.isAllDay = isAllDay
        self.formatted = formatted
        self.weekday = weekday
    }
}

/// Deterministic date/time parser for Reminders write commands.
public enum RemindersDateParser {
    public static func parse(
        _ raw: String,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> ParsedReminderDate {
        try ReminderDateGrammar.parse(raw, now: now, timeZone: timeZone)
    }
}

/// Ordinal recurrence parser & validator for Reminders write commands.
public enum RecurrenceBuilder {
    public static func parse(
        _ expression: String,
        until: String? = nil,
        count: Int? = nil,
        timeZone: TimeZone = .current
    ) throws -> ReminderRecurrenceRecord {
        try RecurrenceGrammar.parse(expression, until: until, count: count, timeZone: timeZone)
    }
}

/// Rich-link URL validator blocking local/script/private-network schemes while allowing public web & safe app links.
public enum ReminderURLValidator {
    public static func validate(_ rawURL: String) throws -> String {
        try RichLinkValidator.validate(rawURL)
    }
}

/// UTF-8 JSON and keyed-archive `REMSmartList.filterData` codec & supported-filter validator.
public enum SmartListFilterCodec {
    public static func encode(_ spec: ReminderSmartListFilterInput) throws -> Data {
        try SmartListFilterEncoder.encode(spec)
    }

    public static func decode(_ data: Data) throws -> (encoding: String, summary: String) {
        try SmartListFilterDecoder.decode(data)
    }
}

/// Public EventKit mutation store seam confined to `RemindersSerialActor`.
public protocol RemindersPublicStore: Sendable {
    func defaultListId() throws -> String?
    func writeIdentifier(for item: ReminderRecord) throws -> String
    func authorizationStatus() -> RemindersAccessStatus
    func lists() throws -> [ReminderListRecord]
    func reminders(includeCompleted: Bool) throws -> [ReminderRecord]
    func createReminder(_ draft: PublicReminderWriteSpec) throws -> ReminderRecord
    /// Returns the native identity observed on the saved object, when available.
    func createReminderWithIdentity(_ draft: PublicReminderWriteSpec) throws
        -> (record: ReminderRecord, nativeId: String?)
    func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord
    func setCompleted(id: String, completed: Bool) throws -> ReminderRecord
    func setCompletedWithReadback(id: String, completed: Bool, previous: ReminderRecord) throws
        -> (before: ReminderRecord, saved: ReminderRecord)
    func deleteReminder(id: String) throws
    func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord
    func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord
    func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord
    func deleteList(id: String) throws
}

public extension RemindersPublicStore {
    func setCompletedWithReadback(id: String, completed: Bool, previous: ReminderRecord) throws
        -> (before: ReminderRecord, saved: ReminderRecord) {
        (previous, try setCompleted(id: id, completed: completed))
    }

    func createReminderWithIdentity(_ draft: PublicReminderWriteSpec) throws
        -> (record: ReminderRecord, nativeId: String?) {
        (try createReminder(draft), nil)
    }

    func writeIdentifier(for item: ReminderRecord) throws -> String { item.id }
    func defaultListId() throws -> String? { nil }
}

extension LiveEventKitRemindersStore {
    public func defaultListId() throws -> String? {
        EKEventStore().defaultCalendarForNewReminders()?.calendarIdentifier
    }
}

/// Normalized Phase 1 EventKit create payload.
public struct PublicReminderWriteSpec: Sendable, Equatable {
    public let title: String
    public let listId: String
    public let notes: String?
    public let due: ParsedReminderDate?
    public let start: ParsedReminderDate?
    public let priority: String?
    public let alarms: [ReminderAlarmRecord]
    public let recurrence: ReminderRecurrenceRecord?
    public let schemeCompatibleURL: String?

    public init(
        title: String,
        listId: String,
        notes: String? = nil,
        due: ParsedReminderDate? = nil,
        start: ParsedReminderDate? = nil,
        priority: String? = nil,
        alarms: [ReminderAlarmRecord] = [],
        recurrence: ReminderRecurrenceRecord? = nil,
        schemeCompatibleURL: String? = nil
    ) {
        self.title = title
        self.listId = listId
        self.notes = notes
        self.due = due
        self.start = start
        self.priority = priority
        self.alarms = alarms
        self.recurrence = recurrence
        self.schemeCompatibleURL = schemeCompatibleURL
    }
}

/// Normalized Phase 1 EventKit update payload.
public struct PublicReminderUpdateSpec: Sendable, Equatable {
    public let title: String?
    public let notes: String?
    public let clearNotes: Bool
    public let due: ParsedReminderDate?
    public let clearDue: Bool
    public let start: ParsedReminderDate?
    public let clearStart: Bool
    public let priority: String?
    public let replaceDateAlarms: [ReminderAlarmRecord]?
    public let replaceLocationAlarm: ReminderAlarmRecord?
    public let clearAlarms: Bool
    public let clearLocation: Bool
    public let preserveNonPublicTriggers: Bool
    public let recurrence: ReminderRecurrenceRecord?
    public let clearRecurrence: Bool
    public let schemeCompatibleURL: String?
    public let clearURL: Bool

    public init(
        title: String? = nil,
        notes: String? = nil,
        clearNotes: Bool = false,
        due: ParsedReminderDate? = nil,
        clearDue: Bool = false,
        start: ParsedReminderDate? = nil,
        clearStart: Bool = false,
        priority: String? = nil,
        replaceDateAlarms: [ReminderAlarmRecord]? = nil,
        replaceLocationAlarm: ReminderAlarmRecord? = nil,
        clearAlarms: Bool = false,
        clearLocation: Bool = false,
        preserveNonPublicTriggers: Bool = true,
        recurrence: ReminderRecurrenceRecord? = nil,
        clearRecurrence: Bool = false,
        schemeCompatibleURL: String? = nil,
        clearURL: Bool = false
    ) {
        self.title = title
        self.notes = notes
        self.clearNotes = clearNotes
        self.due = due
        self.clearDue = clearDue
        self.start = start
        self.clearStart = clearStart
        self.priority = priority
        self.replaceDateAlarms = replaceDateAlarms
        self.replaceLocationAlarm = replaceLocationAlarm
        self.clearAlarms = clearAlarms
        self.clearLocation = clearLocation
        self.preserveNonPublicTriggers = preserveNonPublicTriggers
        self.recurrence = recurrence
        self.clearRecurrence = clearRecurrence
        self.schemeCompatibleURL = schemeCompatibleURL
        self.clearURL = clearURL
    }
}
