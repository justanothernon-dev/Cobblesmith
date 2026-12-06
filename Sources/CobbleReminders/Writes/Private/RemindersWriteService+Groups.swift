import Foundation
import SmithCore

extension RemindersWriteService {
    public func createGroup(
        title: String,
        account: String? = nil,
        lists: [String] = [],
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        let title = try RemindersChecks.title(title)
        let writes = publicWrites
        try await writes.requireAccess()
        let ids = try await writes.listIds(lists, account: account)
        return try await writes.container("group-create", capability: .listsAndGroups,
                                          dryRun: dryRun) { store, result in
            let group = dryRun ? nil : try store.createGroup(title: title, account: account, listIds: ids)
            return result.receipt(id: group?.id, title: title, order: group?.childListIds)
        }
    }

    public func updateGroup(
        target: String,
        newTitle: String? = nil,
        orderedLists: [String]? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        let name = try newTitle.map(RemindersChecks.title)
        guard name != nil || orderedLists != nil else {
            throw RemindersChecks.usage("no_changes", "Pass a change.")
        }
        let writes = publicWrites
        try await writes.requireAccess()
        let ids = try await writes.listIds(orderedLists ?? [], account: nil)
        let ordered = orderedLists == nil ? nil : ids
        return try await writes.container("group-update", capability: .listsAndGroups,
                                          dryRun: dryRun) { store, result in
            var group = try writes.group(target, in: store)
            let existingIds = group.childListIds ?? []
            if let ordered, Set(existingIds) != Set(ordered) {
                throw RemindersChecks.usage("invalid_order", "Include every child list exactly once.")
            }
            if dryRun {
                let order = ordered ?? existingIds
                var changes = name.map { [ReminderFieldChange(field: "title", before: group.title, after: $0)] } ?? []
                if ordered != nil {
                    changes.append(.order("childListIds", before: existingIds, after: order))
                }
                return result.receipt(id: group.id, title: name ?? group.title, order: order, changes: changes)
            }
            group = try store.updateGroupMetadata(group, title: name, ordered: ordered)
            return result.receipt(id: group.id, title: name ?? group.title, order: group.childListIds ?? [])
        }
    }

    public func reorderGroup(
        target: String,
        account: String? = nil,
        placement: ReminderPlacementSpec,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try placement.validate()
        let writes = publicWrites
        return try await writes.container("group-reorder", capability: .listsAndGroups,
                                          dryRun: dryRun) { store, result in
            let group = try writes.group(target, account: account, in: store)
            let siblings = try store.groups().filter { $0.accountId == group.accountId && $0.account == group.account }
            let resolved = try placement.resolving(target: group.id, in: siblings, id: \.id, title: \.title)
            let order =
                dryRun
                ? nil
                : try store.reorderGroup(
                    id: group.id, account: group.accountId,
                    placement: resolved
                ).map(\.id)
            return result.receipt(id: group.id, title: group.title, order: order)
        }
    }

    public func deleteGroup(
        target: String,
        deleteLists: Bool = false,
        force: Bool = false,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        guard !deleteLists || force else {
            throw SmithError(
                code: "force_required", message: "Deleting child lists requires --force.",
                exitCode: .permissionOrGuardBlocked)
        }
        let writes = publicWrites
        return try await writes.container("group-delete", capability: .listsAndGroups,
                                          dryRun: dryRun) { store, result in
            let group = try writes.group(target, in: store)
            if !dryRun { try store.deleteGroup(id: group.id, deleteLists: deleteLists) }
            return result.receipt(id: group.id, title: group.title, deleted: !dryRun)
        }
    }
}

extension RemindersPublicWriteCoordinator {
    func listIds(_ names: [String], account: String?) async throws -> [String] {
        guard !names.isEmpty else { return [] }
        let lists = try await run { try $0.lists() }
        let ids = try names.map { try policy.resolve($0, account: account, in: lists).id }
        guard Set(ids).count == ids.count else {
            throw RemindersChecks.usage("duplicate_list", "Duplicate child list.")
        }
        return ids
    }

    func group(_ target: String, account: String? = nil, in privateStore: any RemindersPrivateStore)
        throws -> ReminderGroupRecord {
        let groups = try privateStore.groups().filter {
            account == nil || $0.accountId == account
                || $0.account?.caseInsensitiveCompare(account ?? "") == .orderedSame
        }
        let group = try Self.match(target, in: groups, id: \.id, title: \.title)
        if policy.restrictsLists {
            let lists = try store.lists()
            for child in group.childListIds ?? [] { _ = try policy.resolve(child, account: nil, in: lists) }
        }
        return group
    }
}
