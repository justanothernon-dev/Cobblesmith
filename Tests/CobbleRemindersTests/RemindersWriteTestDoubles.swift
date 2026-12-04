import CReminderKit
import Foundation
import SmithCore
import CobbleReminders

final class FakePrivateRemindersStore: RemindersPrivateStore, @unchecked Sendable {
    var failMutationError: SmithError?
    var failClone: (any Error)?
    var missingUrgentCapability = false
    var lastPlan: PrivateReminderMutationPlan?
    var storedSmartListFilterData = Data(#"{"custom":"opaque-preserved"}"#.utf8)
    var lastUpdatedSmartListFilterData: Data? = Data("sentinel".utf8)

    func preflightCapabilities(_ required: ReminderKitCapabilities) throws {
        if missingUrgentCapability && required.contains(.urgentAlarms) {
            throw SmithError(
                code: "capability_unavailable",
                message: "Urgent alarm selectors are unavailable on this macOS build.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord {
        if let failMutationError { throw failMutationError }
        lastPlan = plan
        return ReminderRecord(
            id: plan.reminderId,
            title: "Link card task",
            listId: plan.listId,
            listTitle: "Studio Ops",
            flagged: plan.flagged ?? false,
            urgent: plan.urgent ?? false,
            notes: "Keep clean",
            richLinks: plan.replaceURLs ?? plan.addURLs,
            tags: plan.replaceTags ?? plan.addTags,
            messagingHandles: plan.messagingPhones + plan.messagingEmails
        )
    }

    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] {
        [id]
    }

    func cloneReminderTree(
        id: String,
        fromListId: String,
        toListId: String
    ) throws -> (newId: String, subtaskMap: [String: String]) {
        if let failClone { throw failClone }
        return (
            newId: "DDDDDDDD-0000-4000-8000-000000000099",
            subtaskMap: ["BBBBBBBB-0000-4000-8000-000000000021": "DDDDDDDD-0000-4000-8000-000000000100"]
        )
    }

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

    func deleteSection(id: String, listId: String) throws {}

    func reorderSection(
        id: String,
        listId: String,
        placement: ReminderPlacementSpec
    ) throws -> [ReminderSectionSummary] {
        [ReminderSectionSummary(id: id, title: "Morning", listId: listId)]
    }

    func updateListAppearance(
        id: String,
        title: String?,
        appearance: ReminderListAppearanceInput
    ) throws -> ReminderListRecord {
        ReminderListRecord(
            id: id,
            title: title ?? "Studio Ops",
            color: appearance.color,
            emblem: appearance.emoji ?? appearance.emblem
        )
    }

    func setListPinned(id: String, pinned: Bool) throws {}

    func groups() throws -> [ReminderGroupRecord] {
        [ReminderGroupRecord(id: "GRP-1", title: "Work", account: "iCloud", childListIds: ["L-1"])]
    }

    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        ReminderGroupRecord(id: "GRP-NEW", title: title, account: account ?? "iCloud", childListIds: listIds)
    }

    func renameGroup(id: String, title: String) throws -> ReminderGroupRecord {
        ReminderGroupRecord(id: id, title: title, account: "iCloud")
    }

    func setListGroup(listId: String, groupId: String?) throws {}

    func reorderGroupChildLists(groupId: String, orderedListIds: [String]) throws -> ReminderGroupRecord {
        ReminderGroupRecord(id: groupId, title: "Work", account: "iCloud", childListIds: orderedListIds)
    }

    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord] {
        [ReminderGroupRecord(id: id, title: "Work", account: account ?? "iCloud")]
    }

    func deleteGroup(id: String, deleteLists: Bool) throws {}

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

    func deleteSmartList(id: String) throws {}
    func setSmartListPinned(id: String, pinned: Bool) throws {}

    func templates() throws -> [ReminderTemplateRecord] {
        [ReminderTemplateRecord(id: "TPL-1", title: "Release Checklist", sectionCount: 2, itemCount: 2)]
    }

    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        ReminderTemplateRecord(id: "TPL-NEW", title: title)
    }

    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        ReminderListRecord(id: "LIST-FROM-TPL", title: newListTitle, account: account ?? "iCloud")
    }

    func deleteTemplate(id: String) throws {}

    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        ReminderRecord(id: id, title: "Restored item", listId: toListId, listTitle: "Studio Ops")
    }
}
