import CReminderKit
import Foundation
import GrannyCore
import GrannyReminders
import Testing

@Suite("Reminders disposable smoke orphan reaper")
struct RemindersSmokeReaperTests {
    @Test("Refuses prefixes that do not start with granny-ci-smoke-")
    func refusesBroadOrEmptyPrefixes() async {
        let publicStore = FakePublicRemindersStore()
        let service = RemindersWriteService(publicStore: publicStore, privateStore: SmokePrivateStore())
        for unsafe in ["", "Studio", "granny-", "ci-smoke-"] {
            await #expect {
                _ = try await service.reapSmokeOrphans(prefix: unsafe)
            } throws: { error in
                (error as? GrannyError)?.code == "invalid_smoke_prefix"
                    && (error as? GrannyError)?.exitCode == .usageError
            }
        }
        #expect(publicStore.storedLists.count == 4)
    }

    @Test("Reaps orphaned granny-ci-smoke-* containers while leaving real user lists untouched")
    func reapsSmokeOrphansOnly() async throws {
        let publicStore = FakePublicRemindersStore()
        _ = try publicStore.createList(title: "granny-ci-smoke-old-run", account: "iCloud", color: nil)
        let privateStore = SmokePrivateStore()
        let service = RemindersWriteService(publicStore: publicStore, privateStore: privateStore)

        let report = try await service.reapSmokeOrphans()
        #expect(report.templatesRemoved == ["granny-ci-smoke-tpl"])
        #expect(report.smartListsRemoved == ["granny-ci-smoke-sl"])
        #expect(report.listsRemoved == ["granny-ci-smoke-old-run"])
        #expect(report.groupsRemoved == ["granny-ci-smoke-grp"])
        #expect(report.totalRemoved == 4)

        #expect(publicStore.storedLists.map(\.title).contains("Studio Ops"))
        #expect(!publicStore.storedLists.map(\.title).contains("granny-ci-smoke-old-run"))
        #expect(privateStore.remainingTemplateTitles == ["Release Checklist"])
        #expect(privateStore.remainingSmartListTitles == ["Today", "Launch Radar"])
        #expect(privateStore.remainingGroupTitles == ["Work"])
    }
}

private final class SmokePrivateStore: RemindersPrivateStore, @unchecked Sendable {
    var remainingTemplateTitles = ["Release Checklist", "granny-ci-smoke-tpl"]
    var remainingSmartListTitles = ["Today", "Launch Radar", "granny-ci-smoke-sl"]
    var remainingGroupTitles = ["Work", "granny-ci-smoke-grp"]
    private let base = FakePrivateRemindersStore()

    func preflightCapabilities(_ required: ReminderKitCapabilities) throws {}
    func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord {
        try base.applyReminderMutation(plan)
    }
    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] { [id] }
    func cloneReminderTree(id: String, fromListId: String, toListId: String) throws -> (
        newId: String, subtaskMap: [String: String]
    ) {
        try base.cloneReminderTree(id: id, fromListId: fromListId, toListId: toListId)
    }
    func sharees(listId: String) throws -> [ReminderShareeRecord] { try base.sharees(listId: listId) }
    func sections(listId: String) throws -> [ReminderSectionSummary] { try base.sections(listId: listId) }
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary {
        try base.createSection(title: title, listId: listId)
    }
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary {
        try base.renameSection(id: id, listId: listId, title: title)
    }
    func deleteSection(id: String, listId: String) throws {}
    func reorderSection(
        id: String, listId: String, placement: ReminderPlacementSpec
    ) throws -> [ReminderSectionSummary] {
        try base.reorderSection(id: id, listId: listId, placement: placement)
    }
    func updateListAppearance(
        id: String, title: String?, appearance: ReminderListAppearanceInput
    ) throws -> ReminderListRecord {
        try base.updateListAppearance(id: id, title: title, appearance: appearance)
    }
    func setListPinned(id: String, pinned: Bool) throws {}
    func groups() throws -> [ReminderGroupRecord] {
        remainingGroupTitles.map { ReminderGroupRecord(id: "GRP-\($0)", title: $0, account: "iCloud") }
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
    func deleteGroup(id: String, deleteLists: Bool) throws {
        remainingGroupTitles.removeAll { "GRP-\($0)" == id }
    }
    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)] {
        remainingSmartListTitles.map { title in
            let kind = title == "Today" ? "built-in" : "custom"
            let slType = title == "Today"
                ? "com.apple.reminders.smartlist.today"
                : "com.apple.reminders.smartlist.custom"
            return (ReminderSmartListRecord(id: "SL-\(title)", title: title, kind: kind, smartListType: slType), nil)
        }
    }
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
    func deleteSmartList(id: String) throws {
        remainingSmartListTitles.removeAll { "SL-\($0)" == id }
    }
    func setSmartListPinned(id: String, pinned: Bool) throws {}
    func templates() throws -> [ReminderTemplateRecord] {
        remainingTemplateTitles.map { ReminderTemplateRecord(id: "TPL-\($0)", title: $0) }
    }
    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        try base.createTemplate(title: title, fromListId: fromListId)
    }
    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        try base.applyTemplate(id: id, newListTitle: newListTitle, account: account)
    }
    func deleteTemplate(id: String) throws {
        remainingTemplateTitles.removeAll { "TPL-\($0)" == id }
    }
    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        try base.restoreDeletedReminder(id: id, toListId: toListId)
    }
}
