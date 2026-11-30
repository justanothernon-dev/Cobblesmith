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
        try Self.rejectPrivateListFields(group: group, clearGroup: false, appearance: appearance)
        let title = try RemindersPhase0.title(rawTitle)
        let color = try RemindersPhase0.color(appearance?.color)
        try await requireAccess()
        let changes = [ReminderFieldChange(field: "title", after: title)]
            + [color].compactMap { $0.map { ReminderFieldChange(field: "color", after: $0) } }
        guard !dryRun else {
            let preview = ReminderListRecord(id: "", title: title, account: account, color: color)
            return output("list-create", [ReminderChanges.listReceipt("list-create", preview, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        let created = try await run { try $0.createList(title: title, account: account, color: color) }
        return output("list-create", [ReminderChanges.listReceipt("list-create", created, dryRun: false,
                                                                   changes: changes)], dryRun: false)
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
        try Self.rejectPrivateListFields(group: group, clearGroup: clearGroup, appearance: appearance)
        let title = try newTitle.map(RemindersPhase0.title)
        let color = try RemindersPhase0.color(appearance?.color)
        guard title != nil || color != nil else {
            throw RemindersPhase0.usage("no_changes", "Pass a new title or color.")
        }
        try await requireAccess()
        let list = try RemindersWriteTargets.list(target, account: account, in: try await run { try $0.lists() })
        let changes = [
            title.map { ReminderFieldChange(field: "title", before: list.title, after: $0) },
            color.map { ReminderFieldChange(field: "color", before: list.color, after: $0) }
        ].compactMap { $0 }
        guard !dryRun else {
            return output("list-update", [ReminderChanges.listReceipt("list-update", list, dryRun: true,
                                                                       changes: changes)], dryRun: true)
        }
        let updated = try await run { try $0.updateList(id: list.id, title: title, color: color) }
        return output("list-update", [ReminderChanges.listReceipt("list-update", updated, dryRun: false,
                                                                   changes: changes)], dryRun: false)
    }

    func deleteList(
        target: String,
        account: String? = nil,
        force: Bool = false,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        try await requireAccess()
        let list = try RemindersWriteTargets.list(target, account: account, in: try await run { try $0.lists() })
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

    private static func rejectPrivateListFields(
        group: String?,
        clearGroup: Bool,
        appearance: ReminderListAppearanceInput?
    ) throws {
        let fields = [
            group != nil || clearGroup ? "group" : nil,
            appearance?.emblem != nil ? "emblem" : nil,
            appearance?.emoji != nil ? "emoji" : nil
        ].compactMap { $0 }
        guard fields.isEmpty else { throw RemindersPhase0.privateWriteUnavailable(fields) }
    }
}
