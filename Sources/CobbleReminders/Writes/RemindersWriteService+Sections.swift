import Foundation
import SmithCore

/// Section create, rename, delete, and reorder inside one Reminder List, and Recently Deleted restore.
extension RemindersWriteService {
    public func createSection(
        title: String,
        list: String,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        return try await container("section-create") { store in
            let listId = try scopedList(list, account: account, in: store).id
            let section = try store.createSection(title: name, listId: listId)
            return ReminderWriteReceipt(action: "section-create", id: section.id, title: section.title)
        }
    }

    public func renameSection(
        target: String,
        list: String,
        newTitle: String,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(newTitle)
        return try await container("section-rename") { store in
            let listId = try scopedList(list, account: account, in: store).id
            let section = try self.section(target, listId: listId, in: store)
            let renamed = try store.renameSection(id: section.id, listId: listId, title: name)
            return ReminderWriteReceipt(
                action: "section-rename", id: renamed.id, title: renamed.title,
                changes: [.init(field: "title", before: section.title, after: renamed.title)])
        }
    }

    /// Deletes a Section; one that still holds Reminders needs `force`, because Apple deletes its members with it.
    public func deleteSection(
        target: String,
        list: String,
        account: String? = nil,
        force: Bool = false
    ) async throws -> RemindersWritePage {
        try await container("section-delete") { store in
            let listId = try scopedList(list, account: account, in: store).id
            let section = try self.section(target, listId: listId, in: store)
            let members = force ? 0 : try store.reminderCount(inSectionId: section.id, listId: listId)
            guard members == 0 else {
                throw SmithError(
                    code: "section_not_empty", message: "'\(section.title)' still holds \(members) Reminders.",
                    exitCode: .permissionOrGuardBlocked,
                    hint: "Move its Reminders out first, or pass --force to delete the Section with them."
                )
            }
            try store.deleteSection(id: section.id, listId: listId)
            return ReminderWriteReceipt(action: "section-delete", id: section.id, title: section.title, deleted: true)
        }
    }

    public func reorderSection(
        target: String,
        list: String,
        placement: ReminderPlacementSpec,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        try placement.validate()
        return try await container("section-reorder") { store in
            let listId = try scopedList(list, account: account, in: store).id
            let siblings = try store.sections(listId: listId)
            let section = try RemindersChecks.match(
                target, in: siblings, id: \.id, title: \.title,
                notFound: RemindersNotFound.section("No Section named '\(target)' is in this Reminder List."))
            let resolved = try placement.resolving(target: section.id, in: siblings, id: \.id, title: \.title)
            let rows = try store.reorderSection(id: section.id, listId: listId, placement: resolved)
            return ReminderWriteReceipt(
                action: "section-reorder", id: section.id, title: section.title, orderedIds: rows.map(\.id))
        }
    }

    /// Restores a Recently Deleted Reminder into a Reminder List in scope.
    public func restore(
        id: String,
        toList: String,
        account: String? = nil
    ) async throws -> RemindersWritePage {
        guard let uuid = RemindersIdentifier.normalizeUUID(id) else {
            throw RemindersChecks.usage("invalid_identifier", "Supply the deleted Reminder UUID.")
        }
        return try await container("restore") { store in
            let list = try scopedList(toList, account: account, in: store)
            let trashed = try RemindersChecks.match(
                uuid, in: store.deletedReminders(), id: \.id, title: \.title,
                notFound: RemindersNotFound.reminder("No Recently Deleted Reminder has identifier \(uuid)."))
            try policy.requireAllowedDeleted(trashed)
            // Restore stays in the Reminder's own account, whether or not --account was passed.
            if let source = trashed.account, let target = account ?? list.account,
               source.caseInsensitiveCompare(target) != .orderedSame {
                throw SmithError(
                    code: "cross_account_restore_unsupported",
                    message: "Deleted Reminder belongs to a different account.",
                    exitCode: .usageError
                )
            }
            let saved = try store.restoreDeletedReminder(id: uuid, toListId: list.id)
            return Self.reminderReceipt("restore", saved, changes: [
                .init(field: "list", before: trashed.listTitle, after: saved.listTitle)
            ])
        }
    }
}
