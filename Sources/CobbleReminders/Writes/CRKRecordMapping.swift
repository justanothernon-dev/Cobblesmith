import CReminderKit
import Foundation

extension CRKSection {
    var record: ReminderSectionSummary { .init(id: uuid, title: displayName, listId: listUUID) }
}

extension CRKList {
    var record: ReminderListRecord {
        .init(
            id: uuid, title: title, account: accountName, accountId: accountUUID, groupId: parentGroupUUID,
            color: colorSymbolicName, emblem: badgeEmblem, pinned: isPinned, shared: isShared || isSharedToMe,
            sections: sections.map(\.record), supportsMoveAcrossSharedLists: supportsMoveAcrossSharedLists)
    }
}

extension CRKGroup {
    var record: ReminderGroupRecord {
        .init(id: uuid, title: title, account: accountName, accountId: accountUUID, childListIds: childListUUIDs)
    }
}

extension CRKSmartList {
    var record: ReminderSmartListRecord {
        let filter = filterData.flatMap { try? SmartListFilterCodec.decode($0) }
        return .init(
            id: uuid, title: title, kind: "custom", smartListType: "com.apple.reminders.smartlist.custom",
            account: accountUUID, pinned: isPinned, filterEncoding: filter?.encoding,
            filterSummary: filter?.summary)
    }
}

extension CRKTemplate {
    var record: ReminderTemplateRecord {
        .init(id: uuid, title: title, account: accountUUID, sectionCount: sectionCount, itemCount: itemCount)
    }
}

extension CRKDeletedReminder {
    var record: DeletedReminderRecord? {
        guard let id = RemindersIdentifier.normalizeUUID(uuid) else { return nil }
        return .init(
            id: id, title: title, listId: listUUID.flatMap(RemindersIdentifier.normalizeUUID),
            listTitle: listTitle, account: accountName,
            parentId: parentReminderUUID.flatMap(RemindersIdentifier.normalizeUUID),
            subtaskCount: subtaskCount, deletionDate: deletionDate.map(RemindersReadDates.timestamp))
    }
}

extension CRKReminder {
    /// Maps every public and private readback field, joining the owning list and parent titles fetched for it.
    func record(listTitle: String, account: String?, parentTitle: String?) -> ReminderRecord {
        let id = RemindersIdentifier.normalizeUUID(uuid) ?? uuid
        let children = (subtaskRecords ?? []).compactMap(Self.subtask)
        return ReminderRecord(
            id: id, title: title, listId: listUUID, listTitle: listTitle, account: account,
            section: sectionUUID.map { .init(id: $0, title: sectionTitle ?? "", listId: listUUID) },
            parentId: parentReminderUUID, parentTitle: parentTitle, completed: isCompleted,
            completionDate: completionDate.map(RemindersReadDates.timestamp),
            dueDate: RemindersDateParser.format(dueDateComponents, allDay: allDay),
            startDate: RemindersDateParser.format(startDateComponents, allDay: allDay),
            allDay: allDay && dueDateComponents != nil, priority: RemindersPriority.name(priority),
            flagged: isFlagged, urgent: isUrgent, notes: notes.flatMap { $0.isEmpty ? nil : $0 },
            richLinks: richURLStrings, tags: hashtags, subtasks: children,
            openSubtaskCount: children.count { $0.completed != true },
            earlyReminders: (earlyReminderDeltas ?? []).compactMap {
                guard let unit = $0["unit"]?.intValue, let count = $0["count"]?.intValue else { return nil }
                return ReminderEarlyAlertRecord.fromDelta(unit: unit, count: count)
            },
            alarms: alarms.compactMap(Self.alarm), recurrence: recurrenceRules.first.flatMap(Self.recurrence),
            messagingHandles: messagingHandles,
            assignment: assigneeShareeUUID.map { .init(assigneeId: $0) },
            attachments: (imageRecords ?? []).map(Self.attachment),
            deepLink: RemindersIdentifier.reminderDeepLink(for: id))
    }

    private static func subtask(_ data: [String: Any]) -> ReminderSubtaskSummary? {
        guard let id = data["id"] as? String, let title = data["title"] as? String else { return nil }
        let due = data["due"] as? DateComponents
        return .init(
            id: id, title: title, completed: (data["completed"] as? NSNumber)?.boolValue ?? false,
            dueDate: RemindersDateParser.format(due, allDay: due?.hour == nil), allDay: due != nil && due?.hour == nil,
            priority: RemindersPriority.name((data["priority"] as? NSNumber)?.intValue),
            flagged: (data["flagged"] as? NSNumber)?.boolValue ?? false, tags: data["tags"] as? [String] ?? [])
    }

    private static func attachment(_ data: [String: Any]) -> ReminderAttachmentRecord {
        .init(
            kind: data["kind"] as? String ?? "file", filename: data["fileName"] as? String,
            uti: data["uti"] as? String, byteSize: (data["fileSize"] as? NSNumber)?.int64Value,
            width: (data["width"] as? NSNumber)?.int64Value, height: (data["height"] as? NSNumber)?.int64Value)
    }

    static func alarm(_ data: [String: Any]) -> ReminderAlarmRecord? {
        switch data["kind"] as? String {
        case "absolute":
            let date = RemindersDateParser.format(data["dateComponents"] as? DateComponents, allDay: false)
            return date.map { ReminderAlarmRecord(kind: "absolute", absoluteDate: $0) }
        case "relative":
            return (data["relativeOffsetSeconds"] as? NSNumber).map {
                ReminderAlarmRecord(kind: "relative", relativeOffsetSeconds: Int($0.doubleValue))
            }
        case "location":
            return ReminderAlarmRecord(
                kind: "location", locationTitle: data["locationTitle"] as? String,
                latitude: (data["latitude"] as? NSNumber)?.doubleValue,
                longitude: (data["longitude"] as? NSNumber)?.doubleValue,
                radiusMeters: (data["radius"] as? NSNumber)?.doubleValue, proximity: data["proximity"] as? String)
        default:
            return nil
        }
    }

    static func recurrence(_ data: [String: Any]) -> ReminderRecurrenceRecord? {
        guard let frequency = data["frequency"] as? String else { return nil }
        let numbers = { (key: String) in (data[key] as? [NSNumber] ?? []).map(\.intValue) }
        let days = (data["daysOfTheWeek"] as? [[String: NSNumber]] ?? []).compactMap { day -> String? in
            guard let weekday = day["dayOfWeek"]?.intValue else { return nil }
            return RecurrenceWeekday(day: weekday, weekNumber: day["weekNumber"]?.intValue ?? 0)?.token
        }
        let count = (data["occurrenceCount"] as? NSNumber)?.intValue
        return ReminderRecurrenceRecord(
            frequency: frequency, interval: (data["interval"] as? NSNumber)?.intValue ?? 1, daysOfWeek: days,
            daysOfMonth: numbers("daysOfTheMonth"), monthsOfYear: numbers("monthsOfTheYear"),
            setPositions: numbers("setPositions"), count: count.flatMap { $0 > 0 ? $0 : nil },
            endDate: (data["endDate"] as? Date).map(RemindersReadDates.timestamp))
    }
}

extension ReminderListAppearanceInput {
    var crk: CRKListAppearance {
        let appearance = CRKListAppearance()
        if color?.hasPrefix("#") == true {
            appearance.colorHex = color
        } else {
            appearance.colorSymbolicName = color
        }
        appearance.emblemName = emblem
        appearance.emojiBadge = emoji
        return appearance
    }
}

extension ReminderAlarmRecord {
    /// The bridge alarm record: `absolute` (dateComponents), `relative` (seconds), or `location`.
    var crk: [String: Any]? {
        switch kind {
        case "absolute":
            guard let raw = absoluteDate, let date = RemindersDateParser.instant(raw) else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            parts.timeZone = calendar.timeZone
            return ["kind": kind, "dateComponents": parts]
        case "relative":
            return relativeOffsetSeconds.map { ["kind": kind, "relativeOffsetSeconds": NSNumber(value: Double($0))] }
        case "location":
            guard let latitude, let longitude else { return nil }
            return [
                "kind": kind, "locationTitle": locationTitle ?? "Location", "latitude": NSNumber(value: latitude),
                "longitude": NSNumber(value: longitude), "radius": NSNumber(value: radiusMeters ?? 100),
                "proximity": proximity == "leaving" ? "leaving" : "arriving"
            ]
        default:
            return nil
        }
    }
}

extension ReminderRecurrenceRecord {
    /// The bridge rule record; empty day lists are omitted so they round-trip as absent.
    var crk: [String: Any] {
        var rule: [String: Any] = ["frequency": frequency, "interval": NSNumber(value: interval)]
        let days = (daysOfWeek ?? []).compactMap(RecurrenceWeekday.init(token:)).map {
            ["dayOfWeek": NSNumber(value: $0.day), "weekNumber": NSNumber(value: $0.weekNumber)]
        }
        if !days.isEmpty { rule["daysOfTheWeek"] = days }
        let lists = [("daysOfTheMonth", daysOfMonth), ("monthsOfTheYear", monthsOfYear), ("setPositions", setPositions)]
        for (key, values) in lists where values?.isEmpty == false {
            rule[key] = values?.map { NSNumber(value: $0) }
        }
        if let count {
            rule["occurrenceCount"] = NSNumber(value: count)
        } else if let endDate, let end = try? RemindersDateParser.parse(String(endDate.prefix(10)) + " 23:59") {
            rule["endDate"] = end.date
        }
        return rule
    }
}

extension ReminderMutationSpec {
    var crk: CRKReminderMutation {
        let mutation = CRKReminderMutation()
        mutation.reminderUUID = reminderId
        mutation.listUUID = listId
        mutation.reparentToListUUID = reparentToListId
        applyPublicFields(to: mutation)
        applyPrivateFields(to: mutation)
        mutation.moveFirst = placement?.first ?? false
        mutation.moveLast = placement?.last ?? false
        mutation.beforeUUID = placement?.beforeId
        mutation.afterUUID = placement?.afterId
        return mutation
    }

    private func applyPublicFields(to mutation: CRKReminderMutation) {
        mutation.title = title
        mutation.notes = notes
        mutation.clearNotes = clearNotes
        mutation.dueDateComponents = due?.components
        mutation.clearDueDate = clearDue
        mutation.startDateComponents = start?.components
        mutation.clearStartDate = clearStart
        mutation.priority = priority.map { NSNumber(value: RemindersPriority.native($0)) }
        mutation.completedState = completed.map(NSNumber.init(value:))
        mutation.replaceDateAlarms = replaceDateAlarms?.compactMap(\.crk)
        mutation.replaceLocationAlarm = replaceLocationAlarm?.crk
        mutation.clearAlarms = clearAlarms
        mutation.clearLocation = clearLocation
        mutation.recurrenceRuleToSet = recurrence?.crk
        mutation.clearRecurrence = clearRecurrence
    }

    private func applyPrivateFields(to mutation: CRKReminderMutation) {
        mutation.flaggedState = flagged.map(NSNumber.init(value:))
        mutation.urgentState = urgent.map(NSNumber.init(value:))
        mutation.earlyReminderToken = earlyReminder
        mutation.clearEarlyReminder = clearEarlyReminder
        mutation.targetSectionUUID = sectionId
        mutation.clearSection = clearSection
        mutation.targetParentReminderUUID = parentId
        mutation.promoteToTopLevel = promoteToTopLevel
        mutation.subtasksToCreate = subtasks.enumerated().map { index, child in
            var data: [String: Any] = ["title": child.title, "tags": child.tags]
            data["notes"] = child.notes
            if childDueComponents.indices.contains(index) { data["due"] = childDueComponents[index] }
            data["flagged"] = child.flagged.map(NSNumber.init(value:))
            data["priority"] = child.priority.map { NSNumber(value: RemindersPriority.native($0)) }
            return data
        }
        mutation.replaceAllTags = replaceTags
        mutation.tagsToAdd = addTags
        mutation.tagsToRemove = removeTags
        mutation.clearAllTags = clearTags
        mutation.richURLsToAdd = addURLs
        mutation.richURLsToReplaceAll = replaceURLs
        mutation.clearAllRichURLs = clearURLs
        mutation.images = images.map {
            ["data": $0.data, "uti": $0.uti, "width": NSNumber(value: $0.width), "height": NSNumber(value: $0.height)]
        }
        mutation.assignShareeUUID = assignShareeId
        mutation.assignOriginatorShareeUUID = assignOriginatorId
        mutation.clearAssignment = clearAssignment
        mutation.messagingPhones = messagingPhones
        mutation.messagingEmails = messagingEmails
        mutation.clearMessagingContact = clearMessagingContact
    }
}
