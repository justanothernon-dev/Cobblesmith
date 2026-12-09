import Foundation
import SmithCore

/// List Group create, update, reorder, and delete.
extension RemindersWriteService {
    public func createGroup(
        title: String,
        account: String? = nil,
        lists: [String] = []
    ) async throws -> RemindersWritePage {
        let name = try RemindersChecks.title(title)
        return try await container("group-create") { store in
            if let account { _ = try Self.accountLists(account, in: store.lists()) }
            let ids = try listIds(lists, account: account, in: store)
            let group = try store.createGroup(title: name, account: account, listIds: ids)
            return ReminderWriteReceipt(
                action: "group-create", id: group.id, title: name, orderedIds: group.childListIds)
        }
    }

    public func updateGroup(
        target: String,
        newTitle: String? = nil,
        orderedLists: [String]? = nil
    ) async throws -> RemindersWritePage {
        let name = try newTitle.map(RemindersChecks.title)
        guard name != nil || orderedLists != nil else {
            throw RemindersChecks.usage("no_changes", "Pass a change.")
        }
        return try await container("group-update") { store in
            let group = try self.group(target, in: store)
            let ordered = try orderedLists.map { try listIds($0, account: nil, in: store) }
            if let ordered, Set(group.childListIds ?? []) != Set(ordered) {
                throw RemindersChecks.usage("invalid_order", "Include every child list exactly once.")
            }
            let saved = try store.updateGroupMetadata(id: group.id, title: name, orderedListIds: ordered)
            var changes = name.map { [ReminderFieldChange(field: "title", before: group.title, after: $0)] } ?? []
            if ordered != nil {
                changes.append(.init(field: "childListIds", before: group.childListIds?.joined(separator: ", "),
                                     after: saved.childListIds?.joined(separator: ", ")))
            }
            return ReminderWriteReceipt(
                action: "group-update", id: saved.id, title: saved.title, orderedIds: saved.childListIds ?? [],
                changes: changes)
        }
    }

    public func reorderGroup(
        target: String,
        account: String? = nil,
        placement: ReminderPlacementSpec
    ) async throws -> RemindersWritePage {
        try placement.validate()
        return try await container("group-reorder") { store in
            let group = try self.group(target, account: account, in: store)
            let siblings = try store.groups().filter { $0.accountId == group.accountId && $0.account == group.account }
            let resolved = try placement.resolving(target: group.id, in: siblings, id: \.id, title: \.title)
            let order = try store.reorderGroup(id: group.id, account: group.accountId, placement: resolved).map(\.id)
            return ReminderWriteReceipt(action: "group-reorder", id: group.id, title: group.title, orderedIds: order)
        }
    }

    /// Deletes a List Group; deleting its child Reminder Lists too always needs `force`, even when they are empty.
    public func deleteGroup(
        target: String,
        deleteLists: Bool = false,
        force: Bool = false
    ) async throws -> RemindersWritePage {
        guard !deleteLists || force else {
            throw SmithError(
                code: "force_required", message: "Deleting child lists requires --force.",
                exitCode: .permissionOrGuardBlocked)
        }
        return try await container("group-delete") { store in
            let group = try self.group(target, in: store)
            try store.deleteGroup(id: group.id, deleteLists: deleteLists)
            return ReminderWriteReceipt(action: "group-delete", id: group.id, title: group.title, deleted: true)
        }
    }
}
