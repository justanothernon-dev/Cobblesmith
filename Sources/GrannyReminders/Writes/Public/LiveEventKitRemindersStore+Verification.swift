import EventKit
import Foundation
import GrannyCore

extension LiveEventKitRemindersStore {
    func verifyCreated(
        _ draft: PublicReminderWriteSpec, record: ReminderRecord, persisted: EKReminder
    ) throws {
        let expectedPriority = draft.priority == "none" ? nil : draft.priority
        let matches = record.title == draft.title
            && (draft.notes == nil || record.notes == draft.notes)
            && (draft.priority == nil || record.priority == expectedPriority)
            && (draft.schemeCompatibleURL == nil || record.url == draft.schemeCompatibleURL)
            && matchesDate(draft.due, actual: persisted.dueDateComponents)
            && matchesDate(draft.start, actual: persisted.startDateComponents)
            && record.recurrence == draft.recurrence
            && containsAlarms(draft.alarms, in: record.alarms)
        if !matches { throw unverified(record.id, detail: "created fields differed on readback") }
    }

    func verifyUpdated(
        _ mutation: PublicReminderUpdateSpec, record: ReminderRecord, persisted: EKReminder
    ) throws {
        try verifyUpdatedContent(mutation, record: record)
        try verifyUpdatedSchedule(mutation, record: record, persisted: persisted)
    }

    private func verifyUpdatedContent(_ mutation: PublicReminderUpdateSpec, record: ReminderRecord) throws {
        if let title = mutation.title, record.title != title {
            throw unverified(record.id, detail: "updated title differed on readback")
        }
        if (mutation.clearNotes && !(record.notes ?? "").isEmpty)
            || (mutation.notes != nil && record.notes != mutation.notes) {
            throw unverified(record.id, detail: "notes differed on readback")
        }
        if let priority = mutation.priority, record.priority != (priority == "none" ? nil : priority) {
            throw unverified(record.id, detail: "updated priority differed on readback")
        }
        if (mutation.clearURL && record.url != nil)
            || (mutation.schemeCompatibleURL != nil && record.url != mutation.schemeCompatibleURL) {
            throw unverified(record.id, detail: "URL differed on readback")
        }
    }

    private func verifyUpdatedSchedule(
        _ mutation: PublicReminderUpdateSpec, record: ReminderRecord, persisted: EKReminder
    ) throws {
        if (mutation.clearDue && persisted.dueDateComponents != nil)
            || (mutation.due != nil && !matchesDate(mutation.due, actual: persisted.dueDateComponents)) {
            throw unverified(record.id, detail: "due date differed on readback")
        }
        if (mutation.clearStart && persisted.startDateComponents != nil)
            || (mutation.start != nil && !matchesDate(mutation.start, actual: persisted.startDateComponents)) {
            throw unverified(record.id, detail: "start date differed on readback")
        }
        if (mutation.clearRecurrence && record.recurrence != nil)
            || (mutation.recurrence != nil && record.recurrence != mutation.recurrence) {
            throw unverified(record.id, detail: "repeat rule differed on readback")
        }
        try verifyUpdatedAlarms(mutation, record: record)
    }

    private func verifyUpdatedAlarms(_ mutation: PublicReminderUpdateSpec, record: ReminderRecord) throws {
        if mutation.clearAlarms && !record.alarms.isEmpty {
            throw unverified(record.id, detail: "cleared alarms remained on readback")
        }
        if let dateAlarms = mutation.replaceDateAlarms, !containsAlarms(dateAlarms, in: record.alarms) {
            throw unverified(record.id, detail: "date alarms differed on readback")
        }
        if mutation.clearLocation && record.alarms.contains(where: { $0.kind == "location" }) {
            throw unverified(record.id, detail: "cleared location remained on readback")
        }
        if let location = mutation.replaceLocationAlarm, !containsAlarms([location], in: record.alarms) {
            throw unverified(record.id, detail: "location alarm differed on readback")
        }
    }

    private func containsAlarms(_ expected: [ReminderAlarmRecord], in actual: [ReminderAlarmRecord]) -> Bool {
        expected.allSatisfy { wanted in actual.contains { alarmMatches(wanted, actual: $0) } }
    }

    private func alarmMatches(_ expected: ReminderAlarmRecord, actual: ReminderAlarmRecord) -> Bool {
        guard expected.kind == actual.kind else { return false }
        switch expected.kind {
        case "relative":
            return expected.relativeOffsetSeconds == actual.relativeOffsetSeconds
        case "location":
            return expected.proximity == actual.proximity
                && abs((expected.latitude ?? 0) - (actual.latitude ?? 0)) < 0.0001
                && abs((expected.longitude ?? 0) - (actual.longitude ?? 0)) < 0.0001
        default:
            return expected.absoluteDate == actual.absoluteDate
        }
    }

    private func matchesDate(_ expected: ParsedReminderDate?, actual: DateComponents?) -> Bool {
        guard let expected else { return actual == nil }
        guard let actual else { return false }
        let exp = expected.components
        return actual.year == exp.year && actual.month == exp.month && actual.day == exp.day
            && actual.hour == exp.hour && actual.minute == exp.minute
            && (actual.second ?? 0) == (exp.second ?? 0)
    }

    func uncertainOp(_ id: String, detail: String, error: any Error) -> GrannyError {
        GrannyError(
            code: "reminders_write_uncertain",
            message: "EventKit reported an error while \(detail) (\(id)): "
                + (error as NSError).localizedDescription,
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: false,
            nextCommand: id.isEmpty ? "granny reminders lists" : "granny reminders get \(id)"
        )
    }

    func unverified(_ id: String, detail: String) -> GrannyError {
        GrannyError(
            code: "reminder_save_unverified",
            message: "The saved Reminder (\(id)) \(detail).",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: false,
            nextCommand: "granny reminders get \(id)"
        )
    }
}
