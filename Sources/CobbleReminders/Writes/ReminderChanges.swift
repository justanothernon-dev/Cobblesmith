import Foundation
import SmithCore

/// Field diffs reported on Write Receipts, computed from the before and after `ReminderRecord` readbacks.
enum ReminderChanges {
    /// Every field that differs; a create (no `before`) reports each field that holds a value.
    static func diff(before: ReminderRecord?, after: ReminderRecord) -> [ReminderFieldChange] {
        let old = before.map(fields) ?? []
        return fields(after).enumerated().compactMap { index, entry in
            let previous = before == nil ? nil : old[index].value
            guard previous != entry.value else { return nil }
            if before == nil && (entry.value == nil || entry.value == "false") { return nil }
            return ReminderFieldChange(field: entry.field, before: previous, after: entry.value)
        }
    }

    private static func fields(_ item: ReminderRecord) -> [(field: String, value: String?)] {
        let alarms = item.alarms ?? []
        let dateAlarms = alarms.filter { $0.kind != "location" }.map(describe)
        let images = item.attachments?.count ?? 0
        return [
            ("title", item.title), ("list", item.listTitle.isEmpty ? item.listId : item.listTitle),
            ("notes", item.notes), ("due", item.dueDate), ("start", item.startDate), ("priority", item.priority),
            ("completed", String(item.completed == true)), ("alarms", joined(dateAlarms, "; ")),
            ("location", alarms.first { $0.kind == "location" }.map(describe)),
            ("repeat", item.recurrence.map(RemindersChecks.describe)),
            ("flagged", String(item.flagged == true)), ("urgent", String(item.urgent == true)),
            ("earlyReminder", joined((item.earlyReminders ?? []).map(\.label))),
            ("section", item.section.map { $0.title.isEmpty ? $0.id : $0.title }),
            ("parent", item.parentTitle ?? item.parentId), ("tags", joined(item.tags ?? [])),
            ("urls", joined(item.richLinks ?? [])), ("images", images == 0 ? nil : "\(images) attachment(s)"),
            ("subtasks", joined((item.subtasks ?? []).map(\.title))), ("assign", item.assignment?.assigneeId),
            ("messagingContact", joined(item.messagingHandles ?? []))
        ]
    }

    private static func joined(_ values: [String], _ separator: String = ", ") -> String? {
        values.isEmpty ? nil : values.joined(separator: separator)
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
        _ action: String, _ list: ReminderListRecord, deleted: Bool? = nil, changes: [ReminderFieldChange]
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, id: list.id, title: list.title, listId: list.id, listTitle: list.title,
            account: list.account, deleted: deleted, changes: changes
        )
    }

    /// List fields a list create or update reports, comparing the saved list with the previous one.
    static func list(before: ReminderListRecord?, after: ReminderListRecord) -> [ReminderFieldChange] {
        let fields: [(String, KeyPath<ReminderListRecord, String?>)] = [
            ("color", \.color), ("emblem", \.emblem), ("group", \.groupId)
        ]
        let title = before?.title == after.title ? nil : ReminderFieldChange(field: "title", before: before?.title,
                                                                              after: after.title)
        return [title].compactMap { $0 } + fields.compactMap { field, path in
            let old = before?[keyPath: path]
            let new = after[keyPath: path]
            return old == new ? nil : ReminderFieldChange(field: field, before: old, after: new)
        }
    }
}

extension ReminderMutationSpec {
    /// Names of the fields this mutation sets or clears; empty when it would change nothing.
    var fieldNames: [String] {
        let flags: [(String, Bool)] = [
            ("title", title != nil), ("notes", notes != nil || clearNotes), ("due", due != nil || clearDue),
            ("start", start != nil || clearStart), ("priority", priority != nil), ("completed", completed != nil),
            ("alarms", replaceDateAlarms != nil || clearAlarms),
            ("location", replaceLocationAlarm != nil || clearLocation),
            ("repeat", recurrence != nil || clearRecurrence), ("flagged", flagged != nil), ("urgent", urgent != nil),
            ("earlyReminder", earlyReminder != nil || clearEarlyReminder),
            ("section", sectionId != nil || clearSection), ("parent", parentId != nil || promoteToTopLevel),
            ("list", reparentToListId != nil), ("subtasks", !subtasks.isEmpty),
            ("tags", !addTags.isEmpty || replaceTags != nil || !removeTags.isEmpty || clearTags),
            ("urls", !addURLs.isEmpty || replaceURLs != nil || clearURLs), ("images", !images.isEmpty),
            ("assign", assignShareeId != nil || clearAssignment),
            ("messagingContact", !messagingPhones.isEmpty || !messagingEmails.isEmpty || clearMessagingContact),
            ("placement", placement != nil)
        ]
        return flags.filter(\.1).map(\.0)
    }
}
