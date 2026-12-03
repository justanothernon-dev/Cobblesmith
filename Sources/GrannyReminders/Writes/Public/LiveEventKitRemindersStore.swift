// Adapted from remindctl (https://github.com/openclaw/remindctl), MIT License.
// Copyright (c) 2026 Peter Steinberger
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import CReminderKit
import EventKit
import Foundation
import GrannyCore
import Synchronization

/// Public EventKit Reminders store. Every call holds one lock, so EventKit objects never cross threads.
public final class LiveEventKitRemindersStore: RemindersPublicStore, @unchecked Sendable {
    private let operations = Mutex(())
    private var eventStore: EKEventStore?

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
        try saveNewReminder(draft) { _, record in record }
    }

    public func createReminderWithIdentity(_ draft: PublicReminderWriteSpec) throws
        -> (record: ReminderRecord, nativeId: String?) {
        try saveNewReminder(draft) { persisted, record in
            do {
                return (record, try CRKReminderBridge.nativeUUID(ofSavedEventKitReminder: persisted))
            } catch {
                throw SavedReminderWithoutIdentity(
                    failure: unverified(record.id, detail: "could not establish its native identity"))
            }
        }
    }

    private func saveNewReminder<T>(
        _ draft: PublicReminderWriteSpec, readback: (EKReminder, ReminderRecord) throws -> T
    ) throws -> T {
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
            let record = EventKitReminderMapping.record(from: persisted)
            try verifyCreated(draft, record: record, persisted: persisted)
            return try readback(persisted, record)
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
            let record = EventKitReminderMapping.record(from: persisted)
            try verifyUpdated(mutation, record: record, persisted: persisted)
            return record
        }
    }

    public func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        try saveCompletion(id: id, completed: completed).saved
    }

    public func setCompletedWithReadback(id: String, completed: Bool, previous: ReminderRecord) throws
        -> (before: ReminderRecord, saved: ReminderRecord) {
        try saveCompletion(id: id, completed: completed)
    }

    private func saveCompletion(id: String, completed: Bool) throws -> (before: ReminderRecord, saved: ReminderRecord) {
        try locked { store in
            let reminder = try find(store, id: id)
            let before = EventKitReminderMapping.record(from: reminder)
            reminder.isCompleted = completed
            let persisted = try saveAndReload(store, reminder, moving: false)
            let record = EventKitReminderMapping.record(from: persisted)
            try verifyCompletion(completed, before: before, saved: record)
            return (before, record)
        }
    }

    public func deleteReminder(id: String) throws {
        try locked { store in
            let reminder = try find(store, id: id)
            do {
                try store.remove(reminder, commit: true)
            } catch {
                throw uncertainOp(id, detail: "removing Reminder", error: error)
            }
            let doubt = ReminderReadbackMatching.deletionDoubt(notFoundCode: "reminder_not_found") {
                _ = try find(store, id: id)
            }
            if let doubt { throw unverified(id, detail: doubt) }
        }
    }

    public func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord {
        try locked { store in
            let reminder = try find(store, id: id)
            let targetCal = try calendar(store, id: toListId)
            reminder.calendar = targetCal
            let persisted = try saveAndReload(store, reminder, moving: true)
            let record = EventKitReminderMapping.record(from: persisted)
            let expectedList = RemindersIdentifier.normalizeUUID(targetCal.calendarIdentifier)
                ?? targetCal.calendarIdentifier
            guard record.listId == expectedList else {
                throw unverified(record.id, detail: "destination list did not persist")
            }
            return record
        }
    }

    public func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord {
        try locked { store in
            let list = EKCalendar(for: .reminder, eventStore: store)
            list.title = title
            list.source = try source(store, account: account)
            if let color { list.cgColor = EventKitReminderMapping.color(named: color) }
            let candidateId = RemindersIdentifier.normalizeUUID(list.calendarIdentifier) ?? list.calendarIdentifier
            do {
                try store.saveCalendar(list, commit: true)
            } catch {
                throw uncertainOp(candidateId, detail: "saving Reminder List", error: error)
            }
            let savedId = RemindersIdentifier.normalizeUUID(list.calendarIdentifier) ?? list.calendarIdentifier
            guard let reloaded = try? calendar(store, id: savedId), reloaded.title == title,
                  listColorPersisted(color, on: reloaded) else {
                throw unverified(savedId, detail: "created list differed on readback")
            }
            return EventKitReminderMapping.listRecord(from: reloaded, openCount: 0)
        }
    }

    public func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord {
        try locked { store in
            let list = try calendar(store, id: id)
            if let title { list.title = title }
            if let color { list.cgColor = EventKitReminderMapping.color(named: color) }
            do {
                try store.saveCalendar(list, commit: true)
            } catch {
                throw uncertainOp(id, detail: "updating Reminder List", error: error)
            }
            guard let reloaded = try? calendar(store, id: id), title == nil || reloaded.title == title,
                  listColorPersisted(color, on: reloaded) else {
                throw unverified(id, detail: "updated list differed on readback")
            }
            return EventKitReminderMapping.listRecord(from: reloaded, openCount: 0)
        }
    }

    public func deleteList(id: String) throws {
        try locked { store in
            let list = try calendar(store, id: id)
            do {
                try store.removeCalendar(list, commit: true)
            } catch {
                throw uncertainOp(id, detail: "removing Reminder List", error: error)
            }
            let doubt = ReminderReadbackMatching.deletionDoubt(notFoundCode: "list_not_found") {
                _ = try calendar(store, id: id)
            }
            if let doubt { throw unverified(id, detail: "list " + doubt) }
        }
    }
}

extension LiveEventKitRemindersStore {
    private func locked<Value>(_ body: (EKEventStore) throws -> Value) throws -> Value {
        try operations.withLock { _ in
            let store = eventStore ?? {
                let created = EKEventStore()
                eventStore = created
                return created
            }()
            return try body(store)
        }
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

    public func writeIdentifier(for item: ReminderRecord) throws -> String {
        try locked { try find($0, id: item.id, listId: item.listId).calendarItemIdentifier }
    }

    private func find(_ store: EKEventStore, id: String, listId: String? = nil) throws -> EKReminder {
        func inScope(_ reminder: EKReminder) -> Bool {
            guard let listId else { return true }
            guard let calendarId = reminder.calendar?.calendarIdentifier else { return false }
            return calendarId.caseInsensitiveCompare(listId) == .orderedSame
        }
        if let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, inScope(reminder) { return reminder }
        if let normalized = RemindersIdentifier.normalizeUUID(id),
           let reminder = store.calendarItem(withIdentifier: normalized) as? EKReminder, inScope(reminder) {
            return reminder
        }
        var seen = Set<String>()
        var externals: [EKReminder] = []
        let keys = [id] + (RemindersIdentifier.normalizeUUID(id).map { [$0, $0.lowercased()] } ?? [])
        for key in keys {
            for item in store.calendarItems(withExternalIdentifier: key).compactMap({ $0 as? EKReminder })
            where inScope(item) && seen.insert(item.calendarItemIdentifier).inserted {
                externals.append(item)
            }
        }
        if externals.count == 1, let single = externals.first { return single }
        if externals.count > 1 {
            throw GrannyError(
                code: "ambiguous_target",
                message: "Multiple Reminders share external identifier \(id) across lists.",
                exitCode: .ambiguousTarget
            )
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

    private func listColorPersisted(_ requested: String?, on list: EKCalendar) -> Bool {
        ReminderReadbackMatching.listColor(
            requested: requested, savedHex: EventKitReminderMapping.colorHex(list.cgColor)
        )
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
        let expectedListId = reminder.calendar?.calendarIdentifier
        let candidateId = RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
            ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier)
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
        let reloadedId = RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
            ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier)
            ?? reminder.calendarItemIdentifier
        let localId = reminder.calendarItemIdentifier
        guard let expectedListId, let reloaded = store.calendarItem(withIdentifier: localId) as? EKReminder,
              reloaded.calendarItemIdentifier == localId, reloaded.calendar?.calendarIdentifier == expectedListId else {
            throw unverified(reloadedId, detail: "could not be reloaded with its list afterwards")
        }
        return reloaded
    }
}
