import Foundation
import SmithCore

/// Reminder List create, update, pin, and delete, each one `ReminderKit` save.
extension RemindersWriteService {
    public func createList(
        title: String,
        account: String? = nil,
        group: String? = nil,
        appearance: ReminderListAppearanceInput? = nil
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        try ReminderAppearanceCatalog.validate(appearance)
        try policy.requireAllowed(.init(id: "", title: name, account: account))
        return try await container("list-create") { store in
            if let account { _ = try Self.accountLists(account, in: store.lists()) }
            let parent = try group.map { try self.group($0, account: account, in: store) }
            let list = try store.createList(
                title: name, account: account ?? parent?.accountId, groupId: parent?.id, appearance: appearance)
            let changes = ReminderChanges.list(before: nil, after: list)
            return ReminderChanges.listReceipt("list-create", list, changes: changes)
        }
    }

    public func updateList(
        target: String,
        account: String? = nil,
        newTitle: String? = nil,
        group: String? = nil,
        clearGroup: Bool = false,
        appearance: ReminderListAppearanceInput? = nil
    ) async throws -> RemindersWritePage {
        let title = try newTitle.map(RemindersChecks.title)
        try ReminderAppearanceCatalog.validate(appearance)
        try RemindersChecks.conflict([(group != nil, clearGroup)], "list group")
        let styled = appearance.flatMap { $0.color == nil && $0.emblem == nil && $0.emoji == nil ? nil : $0 }
        guard title != nil || styled != nil || group != nil || clearGroup else {
            throw RemindersChecks.usage("no_changes", "Pass a new title, appearance, or List Group.")
        }
        return try await container("list-update") { store in
            let list = try scopedList(target, account: account, in: store)
            if let title { try policy.requireAllowed(.init(id: list.id, title: title, account: list.account)) }
            let groupId = try group.map { try self.group($0, account: list.account, in: store).id }
            let saved = try store.updateListMetadata(
                id: list.id, title: title, groupId: groupId, clearGroup: clearGroup, appearance: styled)
            let changes = ReminderChanges.list(before: list, after: saved)
            return ReminderChanges.listReceipt("list-update", saved, changes: changes)
        }
    }

    /// Deletes a Reminder List; a list that still holds Reminders needs `force`.
    public func deleteList(
        target: String,
        account: String? = nil,
        force: Bool = false
    ) async throws -> RemindersWritePage {
        try await container("list-delete") { store in
            let list = try scopedList(target, account: account, in: store)
            if !force {
                let count = try store.reminderCount(inListId: list.id)
                guard count == 0 else {
                    throw SmithError(
                        code: "list_not_empty", message: "'\(list.title)' still has \(count) Reminders.",
                        exitCode: .permissionOrGuardBlocked,
                        hint: "Pass --force to delete the list together with its Reminders."
                    )
                }
            }
            try store.deleteList(id: list.id)
            return ReminderChanges.listReceipt("list-delete", list, deleted: true, changes: [
                .init(field: "deleted", before: "false", after: "true")
            ])
        }
    }

    public func setListPinned(
        target: String,
        account: String? = nil,
        pinned: Bool
    ) async throws -> RemindersWritePage {
        try await container(pinned ? "list-pin" : "list-unpin") { store in
            let list = try scopedList(target, account: account, in: store)
            try store.setListPinned(id: list.id, pinned: pinned)
            return ReminderWriteReceipt(action: pinned ? "list-pin" : "list-unpin", id: list.id, title: list.title)
        }
    }
}
