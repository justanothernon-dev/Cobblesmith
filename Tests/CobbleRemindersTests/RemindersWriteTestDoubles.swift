@testable import CobbleReminders
import Foundation
import SmithCore

/// Tests supply fresh readbacks explicitly when persisted fields matter.
final class FakeRemindersStore: RemindersStore, @unchecked Sendable {
    static let studio = "11111111-1111-4111-8111-111111111111"
    static let errands = "22222222-2222-4222-8222-222222222222"
    static let local = "33333333-3333-4333-8333-333333333333"
    static let shared = "44444444-4444-4444-8444-444444444444"
    static let task = "AAAAAAAA-0000-4000-8000-000000000010"
    static let twin = "AAAAAAAA-0000-4000-8000-000000000011"
    static let parent = "BBBBBBBB-0000-4000-8000-000000000020"
    static let child = "BBBBBBBB-0000-4000-8000-000000000021"
    static let created = "CCCCCCCC-0000-4000-8000-000000000001"
    static let missing = "FFFFFFFF-0000-4000-8000-999999999999"

    var storedLists: [ReminderListRecord]
    var items: [String: ReminderRecord] = [
        task: .init(id: task, title: "Existing scheduled item", listId: studio, listTitle: "Studio Ops",
                    account: "iCloud", dueDate: "2026-12-01T16:00:00Z"),
        twin: .init(id: twin, title: "Existing scheduled item", listId: errands, listTitle: "Errands",
                    account: "iCloud", completed: true),
        parent: .init(id: parent, title: "Parent task", listId: studio, listTitle: "Studio Ops", account: "iCloud"),
        child: .init(id: child, title: "Child step", listId: studio, listTitle: "Studio Ops", account: "iCloud",
                     parentId: parent, parentTitle: "Parent task")
    ]
    var mutations: [ReminderMutationSpec] = []
    var operations: [String] = []
    var readback: ReminderRecord?
    var mutationError: (any Error)?
    var counts: [String: Int] = [:]
    var trash: [DeletedReminderRecord] = []
    var storedGroups: [ReminderGroupRecord] = [
        .init(id: "GRP-1", title: "Work", account: "iCloud", childListIds: [FakeRemindersStore.errands])
    ]
    var storedSmartListFilterData = Data(#"{"custom":"opaque-preserved"}"#.utf8)
    var lastUpdatedSmartListFilterData: Data? = Data("sentinel".utf8)

    init(supportsMoveAcrossSharedLists: Bool = false) {
        storedLists = [
            .init(id: Self.studio, title: "Studio Ops", account: "iCloud", accountId: "ACC-1"),
            .init(id: Self.errands, title: "Errands", account: "iCloud", accountId: "ACC-1"),
            .init(id: Self.local, title: "Local Scratch", account: "On My Mac", accountId: "ACC-LOCAL"),
            .init(id: Self.shared, title: "Shared Crew", account: "iCloud", accountId: "ACC-1", shared: true)
        ]
        for index in storedLists.indices {
            storedLists[index].supportsMoveAcrossSharedLists = supportsMoveAcrossSharedLists
        }
    }

    func lists() throws -> [ReminderListRecord] {
        operations.append("lists")
        return storedLists
    }

    func list(id: String) throws -> ReminderListRecord? {
        operations.append("list:\(id)")
        return storedLists.first { $0.id == id }
    }

    func defaultList() throws -> ReminderListRecord {
        operations.append("default-list")
        return storedLists[0]
    }

    func reminderCount(inListId: String) throws -> Int {
        operations.append("count:\(inListId)")
        return counts[inListId] ?? items.values.count { $0.listId == inListId }
    }

    func reminder(id: String, listId: String?) throws -> ReminderRecord? {
        operations.append("reminder:\(id):\(listId ?? "-")")
        guard let item = items[id], listId == nil || item.listId == listId else { return nil }
        return item
    }

    func reminderCandidates(inListId: String, includeCompleted: Bool) throws -> [ReminderCandidate] {
        operations.append("candidates:\(inListId):\(includeCompleted)")
        return items.values.filter { $0.listId == inListId && (includeCompleted || $0.completed != true) }
            .sorted { $0.id < $1.id }.map {
                .init(id: $0.id, listId: $0.listId, title: $0.title, completed: $0.completed == true,
                      parentId: $0.parentId)
            }
    }

    func applyReminderMutation(_ spec: ReminderMutationSpec) throws -> ReminderRecord {
        mutations.append(spec)
        if let mutationError { throw mutationError }
        if let readback {
            items[readback.id] = readback
            return readback
        }
        let id = spec.reminderId ?? Self.created
        let old = items[id]
        let list = try requireList(spec.reparentToListId ?? spec.listId)
        let record = ReminderRecord(
            id: id, title: spec.title ?? old?.title ?? "Created", listId: list.id,
            listTitle: list.title, account: list.account, completed: spec.completed ?? old?.completed ?? false
        )
        items[id] = record
        return record
    }

    private func requireList(_ id: String) throws -> ReminderListRecord {
        guard let list = storedLists.first(where: { $0.id == id }) else { throw RemindersNotFound.list() }
        return list
    }

    func deleteReminder(id: String, listId: String) throws {
        operations.append("delete:\(id):\(listId)")
        items.removeValue(forKey: id)
    }

    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] {
        [id]
    }

    func createList(
        title: String, account: String?, groupId: String?, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord {
        operations.append("create-list")
        let list = ReminderListRecord(
            id: Self.created, title: title, account: account, groupId: groupId,
            color: appearance?.color, emblem: appearance?.emoji ?? appearance?.emblem
        )
        storedLists.append(list)
        return list
    }

    func updateListMetadata(
        id: String, title: String?, groupId: String?, clearGroup: Bool, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord {
        operations.append("update-list:\(id)")
        let old = try requireList(id)
        return .init(id: id, title: title ?? old.title, account: old.account, groupId: groupId,
                     color: appearance?.color, emblem: appearance?.emoji ?? appearance?.emblem)
    }

    func setListPinned(id: String, pinned: Bool) throws {
        operations.append("pin-list:\(id):\(pinned)")
    }

    func deleteList(id: String) throws {
        operations.append("delete-list:\(id)")
        storedLists.removeAll { $0.id == id }
    }

    func deletedReminders() throws -> [DeletedReminderRecord] { trash }

    func sharees(listId: String) throws -> [ReminderShareeRecord] {
        [ReminderShareeRecord(id: "SH-1", name: "Alex Rivera", address: "mailto:alex@example.com", currentUser: true)]
    }

    func sections(listId: String) throws -> [ReminderSectionSummary] {
        [ReminderSectionSummary(id: "SEC-1", title: "Morning", listId: listId)]
    }

    func createSection(title: String, listId: String) throws -> ReminderSectionSummary {
        ReminderSectionSummary(id: "SEC-NEW", title: title, listId: listId)
    }

    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary {
        ReminderSectionSummary(id: id, title: title, listId: listId)
    }

    func reminderCount(inSectionId: String, listId: String) throws -> Int {
        operations.append("section-count:\(inSectionId)")
        return items.values.count { $0.listId == listId && $0.section?.id == inSectionId }
    }

    func deleteSection(id: String, listId: String) throws {
        operations.append("section-delete:\(id)")
    }

    func reorderSection(
        id: String,
        listId: String,
        placement: ReminderPlacementSpec
    ) throws -> [ReminderSectionSummary] {
        [ReminderSectionSummary(id: id, title: "Morning", listId: listId)]
    }

    func groups() throws -> [ReminderGroupRecord] { storedGroups }

    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        operations.append("create-group")
        let group = ReminderGroupRecord(id: "GRP-NEW", title: title, account: account, childListIds: listIds)
        storedGroups.append(group)
        return group
    }

    func updateGroupMetadata(id: String, title: String?, orderedListIds: [String]?) throws -> ReminderGroupRecord {
        operations.append("update-group:\(id)")
        guard let index = storedGroups.firstIndex(where: { $0.id == id }) else { throw RemindersNotFound.group() }
        let old = storedGroups[index]
        let group = ReminderGroupRecord(
            id: id, title: title ?? old.title, account: old.account,
            childListIds: orderedListIds ?? old.childListIds ?? []
        )
        storedGroups[index] = group
        return group
    }

    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord] {
        [ReminderGroupRecord(id: id, title: "Work", account: account ?? "iCloud")]
    }

    func deleteGroup(id: String, deleteLists: Bool) throws {
        operations.append("delete-group:\(id):\(deleteLists)")
        if deleteLists, let group = storedGroups.first(where: { $0.id == id }) {
            storedLists.removeAll { group.childListIds?.contains($0.id) == true }
        }
        storedGroups.removeAll { $0.id == id }
    }

    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)] {
        [(
            record: ReminderSmartListRecord(
                id: "SL-1",
                title: "Launch Radar",
                kind: "custom",
                smartListType: "com.apple.reminders.smartlist.custom"
            ),
            rawFilterData: storedSmartListFilterData
        )]
    }

    func createSmartList(
        title: String,
        account: String?,
        filterData: Data,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        storedSmartListFilterData = filterData
        return ReminderSmartListRecord(
            id: "SL-NEW", title: title, kind: "custom",
            smartListType: "com.apple.reminders.smartlist.custom", account: account
        )
    }

    func updateSmartList(
        id: String,
        title: String?,
        filterData: Data?,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        lastUpdatedSmartListFilterData = filterData
        if let filterData { storedSmartListFilterData = filterData }
        return ReminderSmartListRecord(
            id: id, title: title ?? "Launch Radar", kind: "custom",
            smartListType: "com.apple.reminders.smartlist.custom"
        )
    }

    func deleteSmartList(id: String) throws { operations.append("delete-smart-list:\(id)") }
    func setSmartListPinned(id: String, pinned: Bool) throws { operations.append("pin-smart-list:\(id):\(pinned)") }

    func templates() throws -> [ReminderTemplateRecord] {
        [ReminderTemplateRecord(id: "TPL-1", title: "Release Checklist", sectionCount: 2, itemCount: 2)]
    }

    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        ReminderTemplateRecord(id: "TPL-NEW", title: title)
    }

    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        ReminderListRecord(id: "LIST-FROM-TPL", title: newListTitle, account: account ?? "iCloud")
    }

    func deleteTemplate(id: String) throws { operations.append("delete-template:\(id)") }

    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        ReminderRecord(id: id, title: "Restored item", listId: toListId, listTitle: "Studio Ops")
    }
}
