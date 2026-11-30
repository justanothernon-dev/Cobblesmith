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
            sections: sections.map(\.record))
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

extension CRKReminder {
    var record: ReminderRecord { record(id: uuid) }

    func record(id: String) -> ReminderRecord {
        let children = (subtaskRecords ?? []).compactMap { data -> ReminderSubtaskSummary? in
            guard let id = data["id"] as? String, let title = data["title"] as? String else { return nil }
            let due = data["due"] as? DateComponents
            return .init(
                id: id, title: title, completed: data["completed"] as? Bool ?? false,
                dueDate: EventKitReminderMapping.format(due), allDay: due?.hour == nil && due != nil,
                priority: EventKitReminderMapping.priorityName(data["priority"] as? Int ?? 0),
                flagged: data["flagged"] as? Bool ?? false, tags: data["tags"] as? [String] ?? [])
        }
        let early = earlyReminderSummary.flatMap { token -> ReminderEarlyAlertRecord? in
            let amount = token.prefix(while: \.isNumber)
            guard let number = Int(amount) else { return nil }
            return .init(unit: String(token.dropFirst(amount.count)), value: number, label: token)
        }
        return ReminderRecord(
            id: id, title: title, listId: listUUID, listTitle: "",
            section: sectionUUID.map { .init(id: $0, title: sectionTitle ?? "", listId: listUUID) },
            parentId: parentReminderUUID, completed: isCompleted,
            completionDate: completionDate.map(EventKitReminderMapping.iso),
            priority: EventKitReminderMapping.priorityName(priority), flagged: isFlagged, urgent: isUrgent,
            notes: notes, richLinks: richURLStrings, tags: hashtags, subtasks: children,
            openSubtaskCount: children.filter { !$0.completed }.count, earlyReminders: [early].compactMap { $0 },
            messagingHandles: messagingHandles,
            assignment: assigneeShareeUUID.map { .init(assigneeId: $0, assigneeName: "") },
            attachments: (imageRecords ?? []).map {
                .init(
                    kind: $0["kind"] as? String ?? "file", filename: $0["fileName"] as? String,
                    uti: $0["uti"] as? String, byteSize: $0["fileSize"] as? Int64, width: $0["width"] as? Int64,
                    height: $0["height"] as? Int64)
            },
            deepLink: RemindersIdentifier.reminderDeepLink(for: uuid)
        )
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

extension PrivateReminderMutationPlan {
    var crk: CRKReminderMutation {
        let mutation = CRKReminderMutation()
        mutation.reminderUUID = reminderId
        mutation.listUUID = listId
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
            data["flagged"] = child.flagged
            data["priority"] = child.priority.map(EventKitReminderMapping.priorityValue)
            return data
        }
        mutation.replaceAllTags = replaceTags
        mutation.tagsToAdd = addTags
        mutation.tagsToRemove = removeTags
        mutation.clearAllTags = clearTags
        mutation.richURLsToAdd = addURLs
        mutation.richURLsToReplaceAll = replaceURLs
        mutation.clearAllRichURLs = clearURLs
        mutation.images = images.map { ["data": $0.data, "uti": $0.uti, "width": $0.width, "height": $0.height] }
        mutation.assignShareeUUID = assignShareeId
        mutation.assignOriginatorShareeUUID = assignOriginatorId
        mutation.clearAssignment = clearAssignment
        mutation.messagingPhones = messagingPhones
        mutation.messagingEmails = messagingEmails
        mutation.clearMessagingContact = clearMessagingContact
        mutation.moveFirst = placement?.first ?? false
        mutation.moveLast = placement?.last ?? false
        mutation.beforeUUID = placement?.beforeId
        mutation.afterUUID = placement?.afterId
        return mutation
    }
}
