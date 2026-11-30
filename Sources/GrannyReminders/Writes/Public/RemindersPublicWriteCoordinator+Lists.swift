import Foundation
import GrannyCore

/// Basic public Reminder List writes; groups, emblems, and emoji belong to the private write path.
extension RemindersPublicWriteCoordinator {
    func createList(
        title rawTitle: String,
        account: String? = nil,
        group: String? = nil,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let extras = try await listExtras(group: group, account: account, appearance: appearance, clear: false)
        let title = try RemindersPhase0.title(rawTitle)
        try policy.requireAllowed(.init(id: "", title: title, account: account))
        let color = try RemindersPhase0.color(appearance?.color)
        try await requireAccess()
        let badge = appearance?.emoji ?? appearance?.emblem
        let publicChanges = [ReminderFieldChange(field: "title", after: title)]
            + [color].compactMap { $0.map { ReminderFieldChange(field: "color", after: $0) } }
        let changes = publicChanges
            + [badge].compactMap { $0.map { ReminderFieldChange(field: "emblem", after: $0) } }
            + [group].compactMap { $0.map { ReminderFieldChange(field: "group", after: $0) } }
        guard !dryRun else {
            let preview = ReminderListRecord(id: "", title: title, account: account, color: color, emblem: badge)
            return output("list-create", [ReminderChanges.listReceipt("list-create", preview, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        return try await commitList("list-create", changes: changes, publicFields: publicChanges.map(\.field),
                                    extras: extras) {
            try $0.createList(title: title, account: account ?? extras?.accountName, color: color)
        }
    }

    func updateList(
        target: String,
        account: String? = nil,
        newTitle: String? = nil,
        group: String? = nil,
        clearGroup: Bool = false,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        let title = try newTitle.map(RemindersPhase0.title)
        let color = try RemindersPhase0.color(appearance?.color)
        try await requireAccess()
        let list = try await scopedList(target, account: account)
        let extras = try await listExtras(group: group, account: list.account, appearance: appearance,
                                          clear: clearGroup)
        guard title != nil || color != nil || extras != nil else {
            throw RemindersPhase0.usage("no_changes", "Pass a new title or color.")
        }
        if let title { try policy.requireAllowed(.init(id: list.id, title: title, account: list.account)) }
        let publicChanges = [
            title.map { ReminderFieldChange(field: "title", before: list.title, after: $0) },
            color.map { ReminderFieldChange(field: "color", before: list.color, after: $0) }
        ].compactMap { $0 }
        let badge = appearance?.emoji ?? appearance?.emblem
        let extraChanges = [
            badge.map { ReminderFieldChange(field: "emblem", before: list.emblem, after: $0) },
            (group != nil || clearGroup)
                ? ReminderFieldChange(field: "group", before: list.groupTitle ?? list.groupId, after: group)
                : nil
        ].compactMap { $0 }
        let changes = publicChanges + extraChanges
        guard !dryRun else {
            return output("list-update", [ReminderChanges.listReceipt("list-update", list, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        return try await commitList("list-update", changes: changes, publicFields: publicChanges.map(\.field),
                                    extras: extras) {
            if publicChanges.isEmpty { return list }
            return try $0.updateList(id: list.id, title: title, color: color)
        }
    }

    func deleteList(
        target: String,
        account: String? = nil,
        force: Bool = false,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await requireAccess()
        let policy = policy
        let changes = [ReminderFieldChange(field: "deleted", before: "false", after: "true")]
        return try await run { store in
            let list = try policy.resolve(target, account: account, in: try store.lists())
            let totalItems = list.openCount + list.completedCount
            guard totalItems == 0 || force else {
                throw GrannyError(
                    code: "list_not_empty",
                    message: "'\(list.title)' still has \(totalItems) Reminders (\(list.openCount) open, "
                        + "\(list.completedCount) completed).",
                    exitCode: .permissionOrGuardBlocked,
                    hint: "Pass --force to delete the list together with its Reminders."
                )
            }
            if !dryRun {
                do {
                    try store.deleteList(id: list.id)
                } catch where Self.isPostDispatchUncertain(error) {
                    return uncertain(
                        action: "list-delete", id: list.id, committed: [], failed: ["deleted"], error: error
                    )
                }
            }
            return output(
                "list-delete",
                [ReminderChanges.listReceipt("list-delete", list, dryRun: dryRun, changes: changes)],
                dryRun: dryRun
            )
        }
    }
}
