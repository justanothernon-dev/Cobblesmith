import Foundation
import GrannyCore

/// Everything a single-Reminder Write Receipt needs besides the store's returned record.
struct ReminderReceiptDraft: Sendable {
    let action: String
    let title: String
    let list: ReminderListRecord?
    let schedule: ReminderSchedule
    let changes: [ReminderFieldChange]

    func receipt(record: ReminderRecord?, dryRun: Bool) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, status: dryRun ? "dry_run" : "verified", id: record?.id,
            title: dryRun ? title : (record?.title ?? title), listId: record?.listId ?? list?.id,
            listTitle: record?.listTitle ?? list?.title, account: record?.account ?? list?.account, dryRun: dryRun,
            due: schedule.due?.formatted, dueWeekday: schedule.due?.weekday, start: schedule.start?.formatted,
            startWeekday: schedule.start?.weekday, changes: changes, reminder: dryRun ? nil : record
        )
    }
}

/// Field diffs reported on Reminder Write Receipts.
enum ReminderChanges {
    static func create(_ spec: PublicReminderWriteSpec, listTitle: String?) -> [ReminderFieldChange] {
        let fields: [(String, String?)] = [
            ("title", spec.title), ("list", listTitle ?? "default list"), ("notes", spec.notes),
            ("due", spec.due?.formatted), ("start", spec.start?.formatted), ("priority", spec.priority),
            ("alarms", spec.alarms.isEmpty ? nil : spec.alarms.map(describe).joined(separator: "; ")),
            ("repeat", spec.recurrence.map(RemindersPhase0.describe))
        ]
        return fields.compactMap { field in field.1.map { ReminderFieldChange(field: field.0, after: $0) } }
    }

    static func update(_ spec: PublicReminderUpdateSpec, before: ReminderRecord) -> [ReminderFieldChange] {
        var changes: [ReminderFieldChange] = []
        func add(_ field: String, _ old: String?, _ new: String?, when condition: Bool) {
            if condition { changes.append(ReminderFieldChange(field: field, before: old, after: new)) }
        }
        add("title", before.title, spec.title, when: spec.title != nil)
        add("notes", before.notes, spec.notes, when: spec.notes != nil || spec.clearNotes)
        add("due", before.dueDate, spec.due?.formatted, when: spec.due != nil || spec.clearDue)
        add("start", before.startDate, spec.start?.formatted, when: spec.start != nil || spec.clearStart)
        add("priority", before.priority, spec.priority, when: spec.priority != nil)
        let oldAlarms = before.alarms.filter { $0.kind != "location" }.map(describe).joined(separator: "; ")
        add("alarms", oldAlarms, spec.replaceDateAlarms.map { $0.map(describe).joined(separator: "; ") },
            when: spec.replaceDateAlarms != nil || spec.clearAlarms)
        let oldPlace = before.alarms.first { $0.kind == "location" }.map(describe)
        add("location", oldPlace, spec.replaceLocationAlarm.map(describe),
            when: spec.replaceLocationAlarm != nil || spec.clearLocation)
        add("repeat", before.recurrence.map(RemindersPhase0.describe), spec.recurrence.map(RemindersPhase0.describe),
            when: spec.recurrence != nil || spec.clearRecurrence)
        return changes
    }

    static func describe(_ alarm: ReminderAlarmRecord) -> String {
        switch alarm.kind {
        case "relative":
            return "\((alarm.relativeOffsetSeconds ?? 0) / 60) minutes"
        case "location":
            return "\(alarm.proximity ?? "arriving") \(alarm.locationTitle ?? "location")"
        default:
            return alarm.absoluteDate ?? alarm.kind
        }
    }

    static func listReceipt(
        _ action: String,
        _ list: ReminderListRecord,
        dryRun: Bool,
        changes: [ReminderFieldChange]
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, status: dryRun ? "dry_run" : "verified", id: list.id.isEmpty ? nil : list.id,
            title: list.title, listId: list.id.isEmpty ? nil : list.id, listTitle: list.title, account: list.account,
            dryRun: dryRun, deleted: action == "list-delete" && !dryRun ? true : nil, changes: changes
        )
    }
}
