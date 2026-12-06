import CReminderKit
import Foundation
import SmithCore
@testable import CobbleReminders

/// Private store double whose records carry a native identifier distinct from their public alias.
final class SplitIdentityPrivateStore: RemindersPrivateStore, @unchecked Sendable {
    typealias DetailsHook = (ReminderRecord, Int) throws -> ReminderRecord?

    let base = FakePrivateRemindersStore()
    var failIdentityReadback = false
    var nativesByList: [String: [String: String]] = [:]
    var nativeByAlias: [String: String] = [:]
    var detailsHook: DetailsHook?
    var detailsCalls = 0
    var preflights: [ReminderKitCapabilities] = []
    var lastPlan: PrivateReminderMutationPlan?
    var lastReorderPlacement: ReminderPlacementSpec?
    var trash: [DeletedReminderRecord] = []
    var extraSections: [ReminderSectionSummary] = []
    var extraGroups: [ReminderGroupRecord] = []
    var deletedGroupIds: [String] = []

    func reminderDetails(_ item: ReminderRecord) throws -> ReminderRecord {
        detailsCalls += 1
        if let hooked = try detailsHook?(item, detailsCalls) { return hooked }
        return ReminderRecord(
            id: nativeByAlias[item.id] ?? item.id, title: item.title, listId: item.listId,
            listTitle: item.listTitle, parentId: item.parentId, dueDate: item.dueDate,
            subtasks: item.subtasks ?? [], openSubtaskCount: item.openSubtaskCount ?? 0
        )
    }

    func resolveCanonicalAndAliasIds(_ rawId: String, listId: String?) throws
        -> (nativeId: String, aliasId: String?)? {
        if failIdentityReadback { throw SmithError(code: "verification_mismatch", message: "Unloaded alerts.") }
        guard let normalized = RemindersIdentifier.normalizeUUID(rawId) else { return nil }
        if let listId, let native = nativesByList[listId]?[normalized] { return (native, normalized) }
        if let native = nativeByAlias[normalized] { return (native, normalized) }
        if let alias = nativeByAlias.first(where: { $0.value == normalized })?.key { return (normalized, alias) }
        return (normalized, nil)
    }

    func nativeIdentifiers(for items: [ReminderRecord], matching exact: String?) throws -> [String: [String: String]] {
        var result = nativesByList
        for item in items where result[item.listId]?[item.id] == nil {
            result[item.listId, default: [:]][item.id] = nativeByAlias[item.id]
        }
        return result
    }

    func preflightCapabilities(_ required: ReminderKitCapabilities) throws { preflights.append(required) }

    func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord {
        lastPlan = plan
        return ReminderRecord(
            id: nativeByAlias[plan.reminderId] ?? plan.reminderId, title: "Saved", listId: plan.listId,
            listTitle: "Studio Ops"
        )
    }

    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] {
        lastReorderPlacement = placement
        return [id]
    }

    func cloneReminderTree(id: String, fromListId: String, toListId: String) throws
        -> (newId: String, subtaskMap: [String: String]) {
        try base.cloneReminderTree(id: id, fromListId: fromListId, toListId: toListId)
    }
    func sharees(listId: String) throws -> [ReminderShareeRecord] { try base.sharees(listId: listId) }
    func sections(listId: String) throws -> [ReminderSectionSummary] {
        try base.sections(listId: listId) + extraSections
    }
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary {
        try base.createSection(title: title, listId: listId)
    }
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary {
        try base.renameSection(id: id, listId: listId, title: title)
    }
    func deleteSection(id: String, listId: String) throws {}
    func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws
        -> [ReminderSectionSummary] {
        try base.reorderSection(id: id, listId: listId, placement: placement)
    }
    func updateListAppearance(id: String, title: String?, appearance: ReminderListAppearanceInput) throws
        -> ReminderListRecord {
        try base.updateListAppearance(id: id, title: title, appearance: appearance)
    }
    func setListPinned(id: String, pinned: Bool) throws {}
    func groups() throws -> [ReminderGroupRecord] {
        try base.groups() + extraGroups.filter { !deletedGroupIds.contains($0.id) }
    }
    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        try base.createGroup(title: title, account: account, listIds: listIds)
    }
    func renameGroup(id: String, title: String) throws -> ReminderGroupRecord {
        try base.renameGroup(id: id, title: title)
    }
    func setListGroup(listId: String, groupId: String?) throws {}
    func reorderGroupChildLists(groupId: String, orderedListIds: [String]) throws -> ReminderGroupRecord {
        try base.reorderGroupChildLists(groupId: groupId, orderedListIds: orderedListIds)
    }
    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord] {
        try base.reorderGroup(id: id, account: account, placement: placement)
    }
    func deleteGroup(id: String, deleteLists: Bool) throws { deletedGroupIds.append(id) }
    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)] { try base.smartLists() }
    func createSmartList(
        title: String, account: String?, filterData: Data, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        try base.createSmartList(title: title, account: account, filterData: filterData, appearance: appearance)
    }
    func updateSmartList(
        id: String, title: String?, filterData: Data?, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord {
        try base.updateSmartList(id: id, title: title, filterData: filterData, appearance: appearance)
    }
    func deleteSmartList(id: String) throws {}
    func setSmartListPinned(id: String, pinned: Bool) throws {}
    func templates() throws -> [ReminderTemplateRecord] { try base.templates() }
    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        try base.createTemplate(title: title, fromListId: fromListId)
    }
    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        try base.applyTemplate(id: id, newListTitle: newListTitle, account: account)
    }
    func deleteTemplate(id: String) throws {}
    func deletedReminders() throws -> [DeletedReminderRecord] { trash }
    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        try base.restoreDeletedReminder(id: id, toListId: toListId)
    }
}

/// Public store double whose update reports an unverified save after dispatch.
struct UnverifiedUpdatePublicStore: RemindersPublicStore, @unchecked Sendable {
    let base: FakePublicRemindersStore
    var createdNativeId: String?
    var missingBacking = false
    var uncertainCreate = false
    var uncertainDelete = false
    var movedAlias: String?
    var completionReadback: ReminderRecord?
    var records: [ReminderRecord]?
    var writeIdsByList: [String: String] = [:]

    func writeIdentifier(for item: ReminderRecord) throws -> String { writeIdsByList[item.listId] ?? item.id }

    func authorizationStatus() -> RemindersAccessStatus { base.authorizationStatus() }
    func lists() throws -> [ReminderListRecord] { try base.lists() }
    func reminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        try records ?? base.reminders(includeCompleted: includeCompleted)
    }
    func createReminderWithIdentity(_ draft: PublicReminderWriteSpec) throws
        -> (record: ReminderRecord, nativeId: String?) {
        let saved = try createReminder(draft)
        if missingBacking {
            throw SavedReminderWithoutIdentity(failure: .init(code: "verification_mismatch", message: "No backing ID."))
        }
        return (saved, createdNativeId)
    }

    func createReminder(_ draft: PublicReminderWriteSpec) throws -> ReminderRecord {
        let saved = try base.createReminder(draft)
        if uncertainCreate {
            throw SmithError(code: "reminder_save_unverified", message: "Created fields differed on readback.",
                              exitCode: .runtimeOrUncertainFailure, nextCommand: "cobble reminders get \(saved.id)")
        }
        return saved
    }
    func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord {
        throw SmithError(
            code: "reminder_save_unverified", message: "The saved Reminder differed on readback.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: false, nextCommand: "cobble reminders get \(id)"
        )
    }
    func setCompletedWithReadback(id: String, completed: Bool, previous: ReminderRecord) throws
        -> (before: ReminderRecord, saved: ReminderRecord) {
        let before = base.items[id] ?? previous
        return (before, try setCompleted(id: id, completed: completed))
    }

    func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        if let completionReadback, let original = base.items[id] {
            try LiveEventKitRemindersStore().verifyCompletion(completed, before: original, saved: completionReadback)
            return completionReadback
        }
        return try base.setCompleted(id: id, completed: completed)
    }
    func deleteReminder(id: String) throws {
        try base.deleteReminder(id: id)
        if uncertainDelete {
            throw SmithError(code: "reminder_save_unverified", message: "Deletion readback was ambiguous.",
                              exitCode: .runtimeOrUncertainFailure, nextCommand: "cobble reminders get opaque-local-id")
        }
    }
    func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord {
        let moved = try base.moveReminderInPlace(id: id, toListId: toListId)
        guard let movedAlias else { return moved }
        return .init(id: movedAlias, title: moved.title, listId: moved.listId, listTitle: moved.listTitle)
    }
    func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord {
        try base.createList(title: title, account: account, color: color)
    }
    func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord {
        try base.updateList(id: id, title: title, color: color)
    }
    func deleteList(id: String) throws { try base.deleteList(id: id) }
}

struct StubDeletedRemindersReader: RemindersDeletedReading {
    let records: [DeletedReminderRecord]
    func fetchDeletedReminders() throws -> [DeletedReminderRecord] { records }
}
