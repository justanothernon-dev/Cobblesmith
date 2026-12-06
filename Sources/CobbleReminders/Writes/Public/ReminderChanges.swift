import Foundation
import SmithCore

/// Everything a single-Reminder Write Receipt needs besides the store's returned record.
struct ReminderReceiptDraft: Sendable {
    let action: String
    let title: String
    let list: ReminderListRecord?
    let schedule: ReminderSchedule
    let changes: [ReminderFieldChange]
    var publicFields: [String] = []
    var nativeId: String?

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
    static func completion(_ requested: Bool, before: ReminderRecord, saved: ReminderRecord) -> [ReminderFieldChange] {
        if (saved.completed == true) == requested {
            return [.init(
                field: "completed",
                before: String(before.completed == true),
                after: String(saved.completed == true)
            )]
        }
        return [
            ReminderFieldChange(field: "due", before: before.dueDate, after: saved.dueDate),
            ReminderFieldChange(field: "start", before: before.startDate, after: saved.startDate)
        ].filter { $0.before != $0.after }
    }

    static func create(_ spec: PublicReminderWriteSpec, listTitle: String?) -> [ReminderFieldChange] {
        let fields: [(String, String?)] = [
            ("title", spec.title), ("list", listTitle ?? "default list"), ("notes", spec.notes),
            ("due", spec.due?.formatted), ("start", spec.start?.formatted), ("priority", spec.priority),
            ("alarms", spec.alarms.isEmpty ? nil : spec.alarms.map(describe).joined(separator: "; ")),
            ("repeat", spec.recurrence.map(RemindersChecks.describe))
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
        let beforeAlarms = before.alarms ?? []
        let oldAlarms = beforeAlarms.filter { $0.kind != "location" }.map(describe).joined(separator: "; ")
        add("alarms", oldAlarms, spec.replaceDateAlarms.map { $0.map(describe).joined(separator: "; ") },
            when: spec.replaceDateAlarms != nil || spec.clearAlarms)
        let oldPlace = beforeAlarms.first { $0.kind == "location" }.map(describe)
        add("location", oldPlace, spec.replaceLocationAlarm.map(describe),
            when: spec.replaceLocationAlarm != nil || spec.clearLocation)
        add("repeat", before.recurrence.map(RemindersChecks.describe), spec.recurrence.map(RemindersChecks.describe),
            when: spec.recurrence != nil || spec.clearRecurrence)
        return changes
    }

    static func privateCreate(_ plan: PrivateReminderMutationPlan?, contact: String?) -> [ReminderFieldChange] {
        guard let plan else { return [] }
        let fields: [(String, String?)] = [
            ("flagged", plan.flagged.map(String.init)),
            ("urgent", plan.urgent.map(String.init)),
            ("earlyReminder", plan.earlyReminder),
            ("section", plan.sectionId),
            ("parent", plan.parentId),
            ("tags", plan.addTags.isEmpty ? nil : plan.addTags.joined(separator: ", ")),
            ("urls", plan.addURLs.isEmpty ? nil : plan.addURLs.joined(separator: ", ")),
            ("images", plan.imagePaths.isEmpty ? nil : "\(plan.imagePaths.count) image(s)"),
            ("subtasks", plan.subtasks.isEmpty ? nil : "\(plan.subtasks.count) subtask(s)"),
            ("assign", plan.assignShareeId),
            ("messagingContact", contact)
        ]
        return fields.compactMap { entry in entry.1.map { ReminderFieldChange(field: entry.0, after: $0) } }
    }

    static func privateUpdate(
        _ plan: PrivateReminderMutationPlan?,
        contact: String?,
        before: ReminderRecord
    ) -> [ReminderFieldChange] {
        guard let plan else { return [] }
        let beforeTags = before.tags ?? []
        let beforeLinks = before.richLinks ?? []
        let entries: [ReminderFieldChange?] = [
            diff("flagged", String(before.flagged == true), plan.flagged.map(String.init), when: plan.flagged != nil),
            diff("urgent", String(before.urgent == true), plan.urgent.map(String.init), when: plan.urgent != nil),
            diff("earlyReminder", (before.earlyReminders ?? []).first?.label, plan.earlyReminder,
                 when: plan.earlyReminder != nil || plan.clearEarlyReminder),
            diff("section", before.section?.title ?? before.section?.id, plan.sectionId,
                 when: plan.sectionId != nil || plan.clearSection),
            diff("parent", before.parentId, plan.parentId, when: plan.parentId != nil || plan.promoteToTopLevel),
            diff("tags", joined(beforeTags), previewTags(plan, before: beforeTags), when: hasTagEdit(plan)),
            diff("urls", joined(beforeLinks), previewURLs(plan, before: beforeLinks), when: hasURLEdit(plan)),
            diff("images", nil, "\(plan.imagePaths.count) image(s)", when: !plan.imagePaths.isEmpty),
            diff("subtasks", nil, "\(plan.subtasks.count) subtask(s)", when: !plan.subtasks.isEmpty),
            diff("assign", before.assignment?.assigneeId, plan.assignShareeId,
                 when: plan.assignShareeId != nil || plan.clearAssignment),
            diff("messagingContact", joined(before.messagingHandles ?? []), contact,
                 when: contact != nil || plan.clearMessagingContact)
        ]
        return entries.compactMap { $0 }
    }

    private static func diff(_ field: String, _ old: String?, _ new: String?, when condition: Bool)
        -> ReminderFieldChange? {
        condition ? ReminderFieldChange(field: field, before: old, after: new) : nil
    }

    private static func joined(_ values: [String]) -> String? {
        values.isEmpty ? nil : values.joined(separator: ", ")
    }

    private static func hasTagEdit(_ plan: PrivateReminderMutationPlan) -> Bool {
        plan.clearTags || plan.replaceTags != nil || !plan.addTags.isEmpty || !plan.removeTags.isEmpty
    }

    private static func hasURLEdit(_ plan: PrivateReminderMutationPlan) -> Bool {
        plan.clearURLs || plan.replaceURLs != nil || !plan.addURLs.isEmpty
    }

    private static func previewTags(_ plan: PrivateReminderMutationPlan, before: [String]) -> String? {
        guard !plan.clearTags else { return nil }
        let kept = (plan.replaceTags ?? before).filter { tag in
            !plan.removeTags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        let extras = plan.addTags.filter { add in
            !kept.contains { $0.caseInsensitiveCompare(add) == .orderedSame }
        }
        return joined(kept + extras)
    }

    private static func previewURLs(_ plan: PrivateReminderMutationPlan, before: [String]) -> String? {
        plan.clearURLs ? nil : joined((plan.replaceURLs ?? before) + plan.addURLs)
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
