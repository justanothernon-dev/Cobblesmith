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
            let all = try fetch(store, store.predicateForReminders(in: nil))
            let byList = Dictionary(grouping: all, by: \.listId)
            return store.calendars(for: .reminder).map { calendar in
                let id = RemindersIdentifier.normalizeUUID(calendar.calendarIdentifier) ?? calendar.calendarIdentifier
                let items = byList[id] ?? []
                let completed = items.count(where: \.completed)
                return EventKitReminderMapping.listRecord(
                    from: calendar, openCount: items.count - completed, completedCount: completed
                )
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
            let persisted = try saveAndReload(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: persisted)
        }
    }

    public func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            if let title = mutation.title { reminder.title = title }
            if mutation.clearNotes || mutation.notes != nil { reminder.notes = mutation.notes }
            if mutation.clearDue || mutation.due != nil {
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
            let persisted = try saveAndReload(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: persisted)
        }
    }

    public func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            reminder.isCompleted = completed
            let persisted = try saveAndReload(store, reminder, moving: false)
            return EventKitReminderMapping.record(from: persisted)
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
            let persisted = try saveAndReload(store, reminder, moving: true)
            return EventKitReminderMapping.record(from: persisted)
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
        let box = Mutex<Result<[ReminderRecord], GrannyError>?>(nil)
        let done = DispatchSemaphore(value: 0)
        let token = store.fetchReminders(matching: predicate) { reminders in
            if let reminders {
                box.withLock { $0 = .success(reminders.map(EventKitReminderMapping.record)) }
            } else {
                box.withLock {
                    $0 = .failure(GrannyError(
                        code: "eventkit_read_failed", message: "EventKit returned nil while reading Reminders.",
                        exitCode: .runtimeOrUncertainFailure, retrySafe: true
                    ))
                }
            }
            done.signal()
        }
        guard done.wait(timeout: .now() + 30) == .success, let outcome = box.withLock({ $0 }) else {
            store.cancelFetchRequest(token)
            throw GrannyError(code: "reminders_read_timeout", message: "EventKit did not return Reminders in time.",
                              exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
        return try outcome.get()
    }

    private func find(_ store: EKEventStore, id: String) throws -> EKReminder {
        if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder { return reminder }
        let externals = store.calendarItems(withExternalIdentifier: id).compactMap { $0 as? EKReminder }
        if let match = externals.first(where: { !$0.isCompleted }) ?? externals.first { return match }
        if let normalized = RemindersIdentifier.normalizeUUID(id) {
            if let reminder = store.calendarItem(withIdentifier: normalized) as? EKReminder { return reminder }
            let lower = store.calendarItems(withExternalIdentifier: normalized.lowercased())
                .compactMap { $0 as? EKReminder }
            let upper = store.calendarItems(withExternalIdentifier: normalized).compactMap { $0 as? EKReminder }
            let candidates = upper + lower
            if let match = candidates.first(where: { !$0.isCompleted }) ?? candidates.first { return match }
        }
        throw GrannyError(code: "reminder_not_found", message: "No Reminder has identifier \(id).",
                          exitCode: .notFound)
    }

    private func calendar(_ store: EKEventStore, id: String) throws -> EKCalendar {
        if id.isEmpty, let fallback = store.defaultCalendarForNewReminders() { return fallback }
        if let list = store.calendar(withIdentifier: id), list.allowedEntityTypes.contains(.reminder) {
            return list
        }
        let normalized = RemindersIdentifier.normalizeUUID(id)
        if let normalized, let match = store.calendars(for: .reminder).first(where: {
            RemindersIdentifier.normalizeUUID($0.calendarIdentifier) == normalized
        }) {
            return match
        }
        throw GrannyError(code: "list_not_found", message: "No Reminder List has identifier \(id).",
                          exitCode: .notFound)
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

    private func saveAndReload(_ store: EKEventStore, _ reminder: EKReminder, moving: Bool) throws -> EKReminder {
        let candidateId = RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier)
            ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
            ?? reminder.calendarItemIdentifier
        do {
            try store.save(reminder, commit: true)
        } catch let error as NSError where moving && error.domain == "com.apple.reminderkit" && error.code == -3002 {
            throw GrannyError(
                code: "move_rejected", message: "EventKit rejected moving this Reminder between lists.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true,
                hint: "Moves involving shared lists may not be supported; move it in Reminders, then retry other edits."
            )
        } catch {
            throw GrannyError(
                code: "reminders_write_uncertain",
                message: "EventKit reported an error while saving (\(candidateId)): "
                    + (error as NSError).localizedDescription,
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: false,
                nextCommand: "granny reminders get \(candidateId)"
            )
        }
        let reloadedId = RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier)
            ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
            ?? reminder.calendarItemIdentifier
        guard let reloaded = try? find(store, id: reloadedId), reloaded.calendar != nil else {
            throw GrannyError(
                code: "reminder_save_unverified",
                message: "The saved Reminder (\(reloadedId)) could not be verified with its list afterwards.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: false,
                nextCommand: "granny reminders get \(reloadedId)"
            )
        }
        return reloaded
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
