import CReminderKit
import Foundation
import GrannyCore

/// Creates each thread-confined bridge on the service's serial executor.
public struct LiveCRKRemindersPrivateStore: RemindersPrivateStore {
    public init() {}

    private func bridge<T>(_ operation: (CRKReminderBridge) throws -> T) throws -> T {
        do { return try operation(CRKReminderBridge()) } catch {
            let classified = RemindersRuntimeBridge.translateError(error)
            if let id = (error as NSError).userInfo["CRKMutationID"] as? String {
                throw NativeUncertainWrite(id: id, failure: classified)
            }
            throw classified
        }
    }

    public func reminderDetails(_ item: ReminderRecord) throws -> ReminderRecord {
        try bridge {
            try item.merging(privateFields: $0.fetchReminder(byUUID: item.id, inListUUID: item.listId).record)
        }
    }

    public func resolveCanonicalAndAliasIds(_ rawId: String, listId: String?) throws
        -> (nativeId: String, aliasId: String?)? {
        guard let normalized = RemindersIdentifier.normalizeUUID(rawId) else {
            throw GrannyError(code: "verification_mismatch", message: "The saved Reminder has no verifiable UUID.")
        }
        return try bridge { bridge in
            let ids = try bridge.identity(forPublicReminderUUID: normalized, inListUUID: listId)
            guard let native = ids["native"] else {
                throw GrannyError(code: "verification_mismatch", message: "Missing native Reminder identity.")
            }
            return (nativeId: native, aliasId: ids["alias"])
        }
    }

    public func nativeIdentifiers(for items: [ReminderRecord], matching exact: String?) throws
        -> [String: [String: String]] {
        let lists = Set(items.compactMap { RemindersIdentifier.normalizeUUID($0.listId) })
        guard !lists.isEmpty else { return [:] }
        let publicLists = exact.map { id in
            Set(items.filter { $0.id.caseInsensitiveCompare(id) == .orderedSame }.map(\.listId))
        } ?? []
        return try bridge { try $0.nativeUUIDs(inListUUIDs: Array(lists), exactUUID: exact,
                                               publicMatchListUUIDs: Array(publicLists)) }
    }

    public func listDetails(_ list: ReminderListRecord) throws -> ReminderListRecord {
        try bridge { bridge in
            guard let row = try bridge.fetchLists().first(where: { $0.uuid == list.id }) else {
                throw GrannyError(
                    code: "list_not_found", message: "ReminderKit list not found.", exitCode: .notFound)
            }
            return row.record
        }
    }

    public func preflightCapabilities(_ required: ReminderKitCapabilities) throws {
        try bridge { try $0.preflightCapabilities(required) }
    }

    public func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord {
        try bridge { bridge in
            let saved = try bridge.applyPrivateMutation(plan.crk)
            guard saved.uuid == plan.reminderId else {
                throw GrannyError(code: "verification_mismatch", message: "Unexpected ReminderKit readback identity.")
            }
            return saved.record(id: saved.uuid)
        }
    }

    public func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] {
        try bridge {
            try $0.reorderReminderUUID(
                id, inListUUID: listId, beforeReminderUUID: placement.beforeId,
                afterReminderUUID: placement.afterId, moveFirst: placement.first,
                moveLast: placement.last)
        }
    }

    public func cloneReminderTree(
        id: String,
        fromListId: String,
        toListId: String
    ) throws -> (newId: String, subtaskMap: [String: String]) {
        try bridge {
            let result = try $0.cloneReminderTreeUUID(id, fromListUUID: fromListId, toListUUID: toListId)
            return (result.destinationUUID, result.subtaskIDMap)
        }
    }

    public func sharees(listId: String) throws -> [ReminderShareeRecord] {
        try bridge {
            try $0.sharees(inListUUID: listId).compactMap { row in
                guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                return .init(
                    id: id, name: name, address: row["address"] as? String, status: row["status"] as? Int,
                    accessLevel: row["accessLevel"] as? Int, currentUser: row["currentUser"] as? Bool ?? false)
            }
        }
    }

    public func sections(listId: String) throws -> [ReminderSectionSummary] {
        try bridge { try $0.fetchSections(inListUUID: listId).map(\.record) }
    }

    public func createSection(title: String, listId: String) throws -> ReminderSectionSummary {
        try bridge { try $0.createSectionNamed(title, inListUUID: listId).record }
    }

    public func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary {
        try bridge { try $0.renameSectionUUID(id, inListUUID: listId, displayName: title).record }
    }

    public func deleteSection(id: String, listId: String) throws {
        try bridge { try $0.deleteSectionUUID(id, inListUUID: listId) }
    }

    public func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws
        -> [ReminderSectionSummary] {
        try bridge {
            try $0.reorderSectionUUID(
                id, inListUUID: listId, beforeSectionUUID: placement.beforeId,
                afterSectionUUID: placement.afterId, moveFirst: placement.first,
                moveLast: placement.last
            ).map(\.record)
        }
    }

    public func updateListAppearance(
        id: String,
        title: String?,
        appearance: ReminderListAppearanceInput
    ) throws -> ReminderListRecord {
        try bridge { try $0.updateListUUID(id, title: title, appearance: appearance.crk).record }
    }

    public func setListPinned(id: String, pinned: Bool) throws {
        try bridge { try $0.setListPinned(pinned, listUUID: id) }
    }

    public func updateListMetadata(_ list: ReminderListRecord, groupId: String?, clearGroup: Bool,
                                   appearance: ReminderListAppearanceInput?) throws -> ReminderListRecord {
        try bridge { try $0.updateListMetadata(list.id, group: groupId, clearGroup: clearGroup,
                                               appearance: appearance?.crk).record }
    }

    public func updateGroupMetadata(_ group: ReminderGroupRecord, title: String?,
                                    ordered: [String]?) throws -> ReminderGroupRecord {
        try bridge { try $0.updateGroupMetadata(group.id, title: title, ordered: ordered).record }
    }

    public func groups() throws -> [ReminderGroupRecord] {
        try bridge { try $0.fetchGroups().map(\.record) }
    }

    public func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        try bridge { try $0.createGroupNamed(title, inAccountUUID: account, listUUIDs: listIds).record }
    }

    public func renameGroup(id: String, title: String) throws -> ReminderGroupRecord {
        try bridge { try $0.renameGroupUUID(id, title: title).record }
    }

    public func setListGroup(listId: String, groupId: String?) throws {
        try bridge { try $0.setParentGroupUUID(groupId, forListUUID: listId) }
    }

    public func reorderGroupChildLists(groupId: String, orderedListIds: [String]) throws -> ReminderGroupRecord {
        try bridge { try $0.reorderChildListUUIDs(orderedListIds, inGroupUUID: groupId).record }
    }

    public func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws
        -> [ReminderGroupRecord] {
        try bridge {
            try $0.reorderGroupUUID(
                id, inAccountUUID: account, beforeGroupUUID: placement.beforeId,
                afterGroupUUID: placement.afterId, moveFirst: placement.first,
                moveLast: placement.last
            ).map(\.record)
        }
    }

    public func deleteGroup(id: String, deleteLists: Bool) throws {
        try bridge { try $0.deleteGroupUUID(id, deleteContainedLists: deleteLists) }
    }

    public func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)] {
        try bridge { try $0.fetchSmartLists().map { ($0.record, $0.filterData) } }
    }

    public func createSmartList(
        title: String,
        account: String?,
        filterData: Data,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        try bridge {
            try $0.createSmartListNamed(
                title, inAccountUUID: account, filterData: filterData,
                appearance: appearance?.crk
            ).record
        }
    }

    public func updateSmartList(
        id: String,
        title: String?,
        filterData: Data?,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        try bridge {
            try $0.updateSmartListUUID(id, title: title, filterData: filterData, appearance: appearance?.crk).record
        }
    }

    public func deleteSmartList(id: String) throws {
        try bridge { try $0.deleteSmartListUUID(id) }
    }

    public func setSmartListPinned(id: String, pinned: Bool) throws {
        try bridge { try $0.setSmartListPinned(pinned, smartListUUID: id) }
    }

    public func templates() throws -> [ReminderTemplateRecord] {
        try bridge { try $0.fetchTemplates().map(\.record) }
    }

    public func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        try bridge { try $0.createTemplateNamed(title, fromListUUID: fromListId).record }
    }

    public func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        try bridge { try $0.applyTemplateUUID(id, toNewListNamed: newListTitle, inAccountUUID: account).record }
    }

    public func deleteTemplate(id: String) throws {
        try bridge { try $0.deleteTemplateUUID(id) }
    }

    public func deletedReminders() throws -> [DeletedReminderRecord] {
        try LiveDeletedRemindersReader().fetchDeletedReminders()
    }

    public func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        try bridge { try $0.restoreDeletedReminderUUID(id, toListUUID: toListId).record }
    }
}
