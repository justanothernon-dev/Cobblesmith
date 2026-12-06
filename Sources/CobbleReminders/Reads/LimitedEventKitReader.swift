import CReminderKit
import EventKit
import Foundation
import SmithCore
import Synchronization

/// A passive EventKit adapter for the fields available without Full Disk Access.
struct LimitedEventKitReader: RemindersEventKitFallbackReading {
    let dates: RemindersReadDates

    func fetchLists() throws -> [ReminderListRecord] {
        try snapshot(includeCompleted: true).lists
    }

    func fetchReminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        try snapshot(includeCompleted: includeCompleted).reminders
    }

    func snapshot(includeCompleted: Bool) throws -> RemindersReadSnapshot {
        let store = EKEventStore()
        let calendars = store.calendars(for: .reminder)
        guard !calendars.isEmpty else { return .init() }
        let records = try fetch(store, calendars: calendars, includeCompleted: includeCompleted)
        let byList = Dictionary(grouping: records, by: \.listId)
        let lists = calendars.compactMap { calendar -> ReminderListRecord? in
            guard let uuid = Self.listID(calendar) else { return nil }
            let items = byList[uuid] ?? []
            let completed = items.count { $0.completed == true }
            let account = calendar.source
            return .init(
                id: uuid, title: calendar.title, account: account?.title,
                accountId: account.flatMap { RemindersIdentifier.normalizeUUID($0.sourceIdentifier) },
                openCount: items.count - completed, completedCount: completed
            )
        }
        return .init(lists: lists, reminders: records)
    }

    // Convert to Sendable records in the callback before crossing back to the calling thread.
    private func fetch(
        _ store: EKEventStore, calendars: [EKCalendar], includeCompleted: Bool
    ) throws -> [ReminderRecord] {
        let predicate = store.predicateForReminders(in: calendars)
        let result = Mutex<[ReminderRecord]?>(nil)
        let completed = DispatchSemaphore(value: 0)
        let request = store.fetchReminders(matching: predicate) { reminders in
            let records = reminders?.compactMap { reminder in
                includeCompleted || !reminder.isCompleted ? record(reminder) : nil
            }
            result.withLock { $0 = records }
            completed.signal()
        }
        guard completed.wait(timeout: .now() + .seconds(5)) == .success else {
            store.cancelFetchRequest(request)
            throw Self.failure("EventKit timed out while fetching Reminders.")
        }
        guard let records = result.withLock({ $0 }) else {
            throw Self.failure("EventKit could not fetch Reminders.")
        }
        return records.sorted { $0.id < $1.id }
    }

    private func record(_ reminder: EKReminder) -> ReminderRecord? {
        guard let calendar = reminder.calendar, let listID = Self.listID(calendar),
              let uuid = RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
                ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier) else { return nil }
        let due = reminder.dueDateComponents
        return .init(
            id: uuid, title: reminder.title ?? "", listId: listID, listTitle: calendar.title,
            account: calendar.source?.title, completed: reminder.isCompleted,
            completionDate: reminder.completionDate.map(RemindersReadDates.timestamp),
            dueDate: display(due), startDate: display(reminder.startDateComponents),
            allDay: due != nil && due?.hour == nil, priority: RemindersSQLiteReader.priority(Int64(reminder.priority)),
            notes: reminder.notes, url: reminder.url?.absoluteString,
            alarms: (reminder.alarms ?? []).map(Self.alarm),
            recurrence: reminder.recurrenceRules?.first.flatMap(Self.recurrence),
            deepLink: RemindersIdentifier.reminderDeepLink(for: uuid)
        )
    }

    private func display(_ components: DateComponents?) -> String? {
        guard var components else { return nil }
        let allDay = components.hour == nil
        if allDay || components.timeZone == nil { components.timeZone = dates.timeZone }
        guard let date = dates.calendar.date(from: components) else { return nil }
        return allDay ? dates.day(date) : RemindersReadDates.timestamp(date)
    }

    private static func listID(_ calendar: EKCalendar) -> String? {
        RemindersIdentifier.normalizeUUID(calendar.calendarIdentifier)
    }

    private static func alarm(_ alarm: EKAlarm) -> ReminderAlarmRecord {
        if let location = alarm.structuredLocation {
            return .init(
                kind: "location", locationTitle: location.title, latitude: location.geoLocation?.coordinate.latitude,
                longitude: location.geoLocation?.coordinate.longitude, radiusMeters: location.radius,
                proximity: alarm.proximity == .leave ? "leaving" : "arriving"
            )
        }
        if let date = alarm.absoluteDate {
            return .init(kind: "absolute", absoluteDate: RemindersReadDates.timestamp(date))
        }
        return .init(kind: "relative", relativeOffsetSeconds: Int(exactly: alarm.relativeOffset.rounded(.towardZero)))
    }

    private static func recurrence(_ rule: EKRecurrenceRule) -> ReminderRecurrenceRecord? {
        guard let frequency = [EKRecurrenceFrequency.daily: "daily", .weekly: "weekly",
                               .monthly: "monthly", .yearly: "yearly"][rule.frequency] else { return nil }
        let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        let days = (rule.daysOfTheWeek ?? []).map { weekday in
            let ordinal = weekday.weekNumber == 0 ? "" : String(weekday.weekNumber)
            return ordinal + names[weekday.dayOfTheWeek.rawValue - 1]
        }
        let count = rule.recurrenceEnd?.occurrenceCount ?? 0
        return .init(
            frequency: frequency, interval: rule.interval, daysOfWeek: days,
            daysOfMonth: rule.daysOfTheMonth?.map(\.intValue) ?? [],
            monthsOfYear: rule.monthsOfTheYear?.map(\.intValue) ?? [],
            setPositions: rule.setPositions?.map(\.intValue) ?? [],
            count: count > 0 ? count : nil, endDate: rule.recurrenceEnd?.endDate.map(RemindersReadDates.timestamp)
        )
    }

    private static func failure(_ message: String) -> SmithError {
        SmithError(code: "eventkit_read_failed", message: message, exitCode: .runtimeOrUncertainFailure)
    }
}

struct LiveDeletedRemindersReader: RemindersDeletedReading {
    func fetchDeletedReminders() throws -> [DeletedReminderRecord] {
        do {
            return try CRKReminderBridge().fetchDeletedReminders().compactMap { item in
                guard let uuid = RemindersIdentifier.normalizeUUID(item.uuid) else { return nil }
                return .init(
                    id: uuid, title: item.title, listId: item.listUUID.flatMap(RemindersIdentifier.normalizeUUID),
                    listTitle: item.listTitle, account: item.accountName,
                    parentId: item.parentReminderUUID.flatMap(RemindersIdentifier.normalizeUUID),
                    subtaskCount: item.subtaskCount, deletionDate: item.deletionDate.map(RemindersReadDates.timestamp)
                )
            }
        } catch {
            throw RemindersRuntimeBridge.translateError(error)
        }
    }
}
