import CReminderKit
import Foundation
import SmithCore

/// Live `ReminderKit` store; each call opens a thread-confined bridge on the service's serial executor.
public struct LiveCRKRemindersStore: RemindersStore {
    public init() {}

    private func bridge<T>(_ operation: (CRKReminderBridge) throws -> T) throws -> T {
        try Self.runBridgeOperation { try operation(CRKReminderBridge()) }
    }

    static func runBridgeOperation<T>(_ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch let uncertain as NativeUncertainWrite {
            throw uncertain
        } catch {
            let classified = RemindersRuntimeBridge.translateError(error)
            if let id = (error as NSError).userInfo["CRKMutationID"] as? String {
                throw NativeUncertainWrite(id: id, failure: classified)
            }
            throw classified
        }
    }

    /// Runs a targeted fetch, returning nil when the native object does not exist.
    private func optional<T>(_ operation: (CRKReminderBridge) throws -> T) throws -> T? {
        do {
            return try operation(CRKReminderBridge())
        } catch let error as CRKError where error.code == .objectNotFound {
            return nil
        } catch {
            throw RemindersRuntimeBridge.translateError(error)
        }
    }

    /// Joins `listTitle`/`account` from the owning list and `parentTitle` from the owning parent, one targeted
    /// fetch each. Fails closed on list lookup errors so title-based exclusions are never bypassed.
    private func enriched(
        _ dto: CRKReminder, bridge: CRKReminderBridge, afterCommit: Bool = false
    ) throws -> ReminderRecord {
        let list: CRKList
        do {
            list = try bridge.fetchList(byUUID: dto.listUUID)
        } catch {
            let failure = RemindersRuntimeBridge.translateError(error)
            if afterCommit {
                throw NativeUncertainWrite(id: dto.uuid, failure: failure)
            }
            throw failure
        }
        let parent = dto.parentReminderUUID.flatMap { try? bridge.fetchReminder(byUUID: $0, inListUUID: dto.listUUID) }
        return dto.record(listTitle: list.title, account: list.accountName, parentTitle: parent?.title)
    }

    public func lists() throws -> [ReminderListRecord] {
        try bridge { try $0.fetchLists().map(\.record) }
    }

    public func list(id: String) throws -> ReminderListRecord? {
        try optional { try $0.fetchList(byUUID: id).record }
    }

    public func defaultList() throws -> ReminderListRecord {
        try bridge { try $0.fetchDefaultList().record }
    }

    public func reminderCount(inListId: String) throws -> Int {
        try bridge { try $0.fetchReminderCount(inListUUID: inListId).intValue }
    }

    public func reminder(id: String, listId: String?) throws -> ReminderRecord? {
        try optional { bridge in
            try enriched(try bridge.fetchReminder(byUUID: id, inListUUID: listId), bridge: bridge)
        }
    }

    public func reminderCandidates(inListId: String, includeCompleted: Bool) throws -> [ReminderCandidate] {
        try bridge {
            try $0.fetchReminderCandidates(inListUUID: inListId, includeCompleted: includeCompleted).map {
                ReminderCandidate(
                    id: $0.uuid, listId: $0.listUUID, title: $0.title, completed: $0.isCompleted,
                    parentId: $0.parentReminderUUID)
            }
        }
    }

    public func applyReminderMutation(_ spec: ReminderMutationSpec) throws -> ReminderRecord {
        try bridge { bridge in
            let saved = try bridge.applyReminderMutation(spec.crk)
            if let id = spec.reminderId, saved.uuid.caseInsensitiveCompare(id) != .orderedSame {
                throw NativeUncertainWrite(
                    id: saved.uuid,
                    failure: SmithError(
                        code: "verification_mismatch",
                        message: "Unexpected ReminderKit readback identity.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                )
            }
            return try enriched(saved, bridge: bridge, afterCommit: true)
        }
    }

    public func deleteReminder(id: String, listId: String) throws {
        try bridge { try $0.deleteReminderUUID(id, inListUUID: listId) }
    }

    public func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] {
        try bridge {
            try $0.reorderReminderUUID(
                id, inListUUID: listId, beforeReminderUUID: placement.beforeId,
                afterReminderUUID: placement.afterId, moveFirst: placement.first, moveLast: placement.last)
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

    public func createList(
        title: String, account: String?, groupId: String?, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord {
        try bridge {
            try $0.createListNamed(
                title, inAccountUUID: account, parentGroupUUID: groupId, appearance: appearance?.crk
            ).record
        }
    }

    public func updateListMetadata(
        id: String, title: String?, groupId: String?, clearGroup: Bool, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord {
        try bridge {
            try $0.updateListMetadata(
                id, title: title, group: groupId, clearGroup: clearGroup, appearance: appearance?.crk
            ).record
        }
    }

    public func setListPinned(id: String, pinned: Bool) throws {
        try bridge { try $0.setListPinned(pinned, listUUID: id) }
    }

    public func deleteList(id: String) throws {
        try bridge { try $0.deleteListUUID(id) }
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

    public func reminderCount(inSectionId: String, listId: String) throws -> Int {
        try bridge { try $0.fetchReminderCount(inSectionUUID: inSectionId, listUUID: listId).intValue }
    }

    public func deleteSection(id: String, listId: String) throws {
        try bridge { try $0.deleteSectionUUID(id, inListUUID: listId) }
    }

    public func reorderSection(
        id: String, listId: String, placement: ReminderPlacementSpec
    ) throws -> [ReminderSectionSummary] {
        try bridge {
            try $0.reorderSectionUUID(
                id, inListUUID: listId, beforeSectionUUID: placement.beforeId,
                afterSectionUUID: placement.afterId, moveFirst: placement.first, moveLast: placement.last
            ).map(\.record)
        }
    }

    public func groups() throws -> [ReminderGroupRecord] {
        try bridge { try $0.fetchGroups().map(\.record) }
    }

    public func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        try bridge { try $0.createGroupNamed(title, inAccountUUID: account, listUUIDs: listIds).record }
    }

    public func updateGroupMetadata(id: String, title: String?, orderedListIds: [String]?) throws
        -> ReminderGroupRecord {
        try bridge { try $0.updateGroupMetadata(id, title: title, ordered: orderedListIds).record }
    }

    public func reorderGroup(
        id: String, account: String?, placement: ReminderPlacementSpec
    ) throws -> [ReminderGroupRecord] {
        try bridge {
            try $0.reorderGroupUUID(
                id, inAccountUUID: account, beforeGroupUUID: placement.beforeId,
                afterGroupUUID: placement.afterId, moveFirst: placement.first, moveLast: placement.last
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
        title: String, account: String?, filterData: Data, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        try bridge {
            try $0.createSmartListNamed(
                title, inAccountUUID: account, filterData: filterData, appearance: appearance?.crk
            ).record
        }
    }

    public func updateSmartList(
        id: String, title: String?, filterData: Data?, appearance: ReminderListAppearanceInput?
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
        try bridge { try $0.fetchDeletedReminders().compactMap(\.record) }
    }

    public func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        try bridge { bridge in
            try enriched(
                try bridge.restoreDeletedReminderUUID(id, toListUUID: toListId), bridge: bridge, afterCommit: true
            )
        }
    }
}
