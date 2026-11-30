// Adapted from remindctl (https://github.com/openclaw/remindctl), MIT License.
// Copyright (c) 2026 Peter Steinberger
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import EventKit
import Foundation
import GrannyCore
import Synchronization

/// Public EventKit Reminders store. Every call holds one lock, so EventKit objects never cross threads.
public final class LiveEventKitRemindersStore: RemindersPublicStore, @unchecked Sendable {
    private let operations = Mutex(())
    private let eventStore = EKEventStore()

    public init() {}

    public func authorizationStatus() -> RemindersAccessStatus {
        LiveSystemEnvironment.remindersAuthorizationStatus()
    }

    public func lists() throws -> [ReminderListRecord] {
        try locked { store in
            let open = try fetch(store, store.predicateForIncompleteReminders(
                withDueDateStarting: nil, ending: nil, calendars: nil
            ))
            let counts = Dictionary(grouping: open, by: \.listId).mapValues(\.count)
            return store.calendars(for: .reminder).map {
                EventKitReminderMapping.listRecord(from: $0, openCount: counts[$0.calendarIdentifier] ?? 0)
            }
        }
    }

    public func reminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        try locked { store in
            let predicate = includeCompleted
                ? store.predicateForReminders(in: nil)
                : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
            return try fetch(store, predicate)
        }
    }

    public func createReminder(_ draft: PublicReminderWriteSpec) throws -> ReminderRecord {
        try locked { store in
            let reminder = EKReminder(eventStore: store)
            reminder.calendar = try calendar(store, id: draft.listId)
            reminder.title = draft.title
            reminder.notes = draft.notes
            reminder.priority = draft.priority.map(EventKitReminderMapping.priorityValue) ?? 0
            reminder.url = draft.schemeCompatibleURL.flatMap(URL.init(string:))
            // Due components must exist before a recurrence rule is attached, or EventKit rejects the rule.
            reminder.dueDateComponents = draft.due?.components
            reminder.startDateComponents = draft.start?.components
            draft.alarms.compactMap(EventKitReminderMapping.alarm).forEach(reminder.addAlarm)
            if let recurrence = draft.recurrence {
                reminder.addRecurrenceRule(try rule(recurrence))
            }
            try save(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: reminder)
        }
    }

    public func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            if let title = mutation.title { reminder.title = title }
            if mutation.clearNotes || mutation.notes != nil { reminder.notes = mutation.notes }
            if mutation.clearDue || mutation.due != nil {
                reminder.dueDateComponents = nil
                reminder.dueDateComponents = mutation.due?.components
            }
            if mutation.clearStart || mutation.start != nil {
                reminder.startDateComponents = mutation.start?.components
            }
            if let priority = mutation.priority {
                reminder.priority = EventKitReminderMapping.priorityValue(priority)
            }
            ReminderAlarmMutation.apply(mutation, to: reminder)
            if mutation.clearRecurrence || mutation.recurrence != nil {
                (reminder.recurrenceRules ?? []).forEach(reminder.removeRecurrenceRule)
            }
            if let recurrence = mutation.recurrence {
                reminder.addRecurrenceRule(try rule(recurrence))
            }
            if mutation.clearURL {
                reminder.url = nil
            } else if let url = mutation.schemeCompatibleURL {
                reminder.url = URL(string: url)
            }
            try save(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: reminder)
        }
    }

    public func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            reminder.isCompleted = completed
            try save(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: reminder)
        }
    }

    public func deleteReminder(id: String) throws {
        try locked { store in
            let reminder = try find(store, id: id)
            try translate { try store.remove(reminder, commit: true) }
        }
    }

    public func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            reminder.calendar = try calendar(store, id: toListId)
            try save(store, reminder, moving: true)
            return EventKitReminderMapping.record(from: reminder)
        }
    }

    public func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord {
        try locked { store in
            let list = EKCalendar(for: .reminder, eventStore: store)
            list.title = title
            list.source = try source(store, account: account)
            if let color { list.cgColor = EventKitReminderMapping.color(named: color) }
            try translate { try store.saveCalendar(list, commit: true) }
            return EventKitReminderMapping.listRecord(from: list, openCount: 0)
        }
    }

    public func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord {
        try locked { store in
            let list = try calendar(store, id: id)
            if let title { list.title = title }
            if let color { list.cgColor = EventKitReminderMapping.color(named: color) }
            try translate { try store.saveCalendar(list, commit: true) }
            return EventKitReminderMapping.listRecord(from: list, openCount: 0)
        }
    }

    public func deleteList(id: String) throws {
        try locked { store in
            let list = try calendar(store, id: id)
            try translate { try store.removeCalendar(list, commit: true) }
        }
    }
}

extension LiveEventKitRemindersStore {
    private func locked<Value>(_ body: (EKEventStore) throws -> Value) throws -> Value {
        try operations.withLock { _ in try body(eventStore) }
    }

    private func fetch(_ store: EKEventStore, _ predicate: NSPredicate) throws -> [ReminderRecord] {
        let box = Mutex<[ReminderRecord]?>(nil)
        let done = DispatchSemaphore(value: 0)
        store.fetchReminders(matching: predicate) { reminders in
            box.withLock { $0 = (reminders ?? []).map(EventKitReminderMapping.record) }
            done.signal()
        }
        guard done.wait(timeout: .now() + 30) == .success, let records = box.withLock({ $0 }) else {
            throw GrannyError(code: "reminders_read_timeout", message: "EventKit did not return Reminders in time.",
                              exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
        return records
    }

    private func find(_ store: EKEventStore, id: String) throws -> EKReminder {
        if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder { return reminder }
        throw GrannyError(code: "reminder_not_found", message: "No Reminder has identifier \(id).",
                          exitCode: .notFound)
    }

    private func calendar(_ store: EKEventStore, id: String) throws -> EKCalendar {
        if id.isEmpty, let fallback = store.defaultCalendarForNewReminders() { return fallback }
        guard let list = store.calendar(withIdentifier: id), list.allowedEntityTypes.contains(.reminder) else {
            throw GrannyError(code: "list_not_found", message: "No Reminder List has identifier \(id).",
                              exitCode: .notFound)
        }
        return list
    }

    private func source(_ store: EKEventStore, account: String?) throws -> EKSource {
        let fallback = store.defaultCalendarForNewReminders()?.source
        guard let account else {
            if let fallback { return fallback }
            throw GrannyError(code: "account_not_found", message: "No default Reminders account is set.",
                              exitCode: .notFound, hint: "Pass --account with an account name.")
        }
        let sources = Set(store.calendars(for: .reminder).compactMap(\.source))
        guard let match = sources.first(where: { $0.title.caseInsensitiveCompare(account) == .orderedSame }) else {
            throw GrannyError(code: "account_not_found", message: "No Reminders account is named \(account).",
                              exitCode: .notFound)
        }
        return match
    }

    private func rule(_ record: ReminderRecurrenceRecord) throws -> EKRecurrenceRule {
        guard let rule = EventKitReminderMapping.recurrenceRule(from: record) else {
            throw GrannyError(code: "invalid_recurrence", message: "The repeat rule cannot be expressed in EventKit.",
                              exitCode: .usageError)
        }
        return rule
    }

    private func save(_ store: EKEventStore, _ reminder: EKReminder, moving: Bool) throws {
        do {
            try store.save(reminder, commit: true)
        } catch let error as NSError where moving && error.domain == "com.apple.reminderkit" && error.code == -3002 {
            throw GrannyError(
                code: "move_rejected", message: "EventKit rejected moving this Reminder between lists.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true,
                hint: "Moves involving shared lists may not be supported; move it in Reminders, then retry other edits."
            )
        } catch {
            throw writeError(error)
        }
        guard reminder.calendar != nil else {
            let liveId = RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
                ?? reminder.calendarItemIdentifier
            throw GrannyError(
                code: "reminder_save_unverified",
                message: "The saved Reminder (\(liveId)) has no list afterwards.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: false,
                nextCommand: "granny reminders get \(liveId)"
            )
        }
    }

    private func translate(_ body: () throws -> Void) throws {
        do { try body() } catch { throw writeError(error) }
    }

    private func writeError(_ error: any Error) -> GrannyError {
        if let error = error as? GrannyError { return error }
        return GrannyError(code: "reminders_write_failed", message: "EventKit refused the change: "
                           + (error as NSError).localizedDescription, exitCode: .runtimeOrUncertainFailure)
    }
}
