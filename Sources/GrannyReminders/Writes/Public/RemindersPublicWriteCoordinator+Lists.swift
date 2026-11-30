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
        let changes = [ReminderFieldChange(field: "title", after: title)]
            + [color].compactMap { $0.map { ReminderFieldChange(field: "color", after: $0) } }
        guard !dryRun else {
            let preview = ReminderListRecord(id: "", title: title, account: account, color: color)
            return output("list-create", [ReminderChanges.listReceipt("list-create", preview, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        return try await commitList("list-create", changes: changes, extras: extras) {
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
        let changes = [
            title.map { ReminderFieldChange(field: "title", before: list.title, after: $0) },
            color.map { ReminderFieldChange(field: "color", before: list.color, after: $0) }
        ].compactMap { $0 }
        guard !dryRun else {
            return output("list-update", [ReminderChanges.listReceipt("list-update", list, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        return try await commitList("list-update", changes: changes, extras: extras) {
            if changes.isEmpty { return list }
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
        let list = try await scopedList(target, account: account)
        guard list.openCount == 0 || force else {
            throw GrannyError(
                code: "list_not_empty",
                message: "'\(list.title)' still has \(list.openCount) open Reminders.",
                exitCode: .permissionOrGuardBlocked,
                hint: "Pass --force to delete the list together with its Reminders."
            )
        }
        let changes = [ReminderFieldChange(field: "deleted", before: "false", after: "true")]
        guard !dryRun else {
            return output("list-delete", [ReminderChanges.listReceipt("list-delete", list, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        try await run { try $0.deleteList(id: list.id) }
        return output("list-delete", [ReminderChanges.listReceipt("list-delete", list, dryRun: false,
                                                                   changes: changes)], dryRun: false)
    }
}
