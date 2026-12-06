import CReminderKit
import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders private write validation and receipts")
struct RemindersPrivateWritesUnitTests {
    let item = "AAAAAAAA-0000-4000-8000-000000000010"

    @Test func configuredDestinationAndDeniedRename() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(
            publicStore: store, privateStore: FakePrivateRemindersStore(),
            config: .init(
                defaultList: .init(title: "Errands", account: "iCloud"),
                excludeLists: ["Hidden"]))
        let saved = try await service.create(.init(title: "Example"))
        #expect(saved.results.first?.listTitle == "Errands")
        await #expect(throws: SmithError.self) {
            _ = try await service.updateList(target: "Errands", newTitle: "Hidden")
        }
    }

    @Test func earlyReminderCannotSurviveClearingItsAnchor() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(publicStore: store, privateStore: FakePrivateRemindersStore())
        await #expect(throws: SmithError.self) {
            _ = try await service.update(.init(targetId: item, clearDue: true, earlyReminder: "2h"))
        }
        #expect(store.lastUpdateSpec == nil)
    }

    @Test func mergedReadbackRetainsPublicAndPrivateFields() async throws {
        let service = RemindersWriteService(
            publicStore: FakePublicRemindersStore(),
            privateStore: FakePrivateRemindersStore())
        let saved = try await service.create(
            .init(
                title: "Fixture", list: "Errands", notes: "A distinct note",
                due: "2026-12-12", flagged: true, tags: ["sample"]))
        let item = try #require(saved.results.first?.reminder)
        #expect(item.title == "Fixture" && item.notes == "A distinct note" && item.dueDate == "2026-12-12")
        #expect(item.flagged == true && item.tags == ["sample"] && item.listTitle == "Errands")
    }

    @Test func restrictedSourcesCannotBeDeletedOrCompleted() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(
            publicStore: store, privateStore: FakePrivateRemindersStore(),
            config: .init(lists: ["Errands"]))
        await #expect(throws: SmithError.self) { _ = try await service.delete(targets: [item]) }
        await #expect(throws: SmithError.self) {
            _ = try await service.setCompleted(targets: [item], completed: true)
        }
        #expect(store.items[item]?.completed == nil)
    }

    @Test func manualOrderingIncludesVerifiedIDs() async throws {
        let service = RemindersWriteService(
            publicStore: FakePublicRemindersStore(),
            privateStore: FakePrivateRemindersStore())
        let result = try await service.reorder(.init(targetId: item, placement: .init(first: true)))
        #expect(result.results.first?.orderedIds == [item])
        await #expect(throws: SmithError.self) {
            _ = try await service.reorder(.init(targetId: item, placement: .init(first: true, last: true)))
        }
    }

    @Test func mismatchedSectionReadbackReturnsUncertainAfterCreate() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(publicStore: store, privateStore: FakePrivateRemindersStore())
        let output = try await service.create(.init(title: "Sectioned", list: "Errands", section: "Morning"))
        #expect(store.createdCount == 1)
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure && output.results.first?.retrySafe == false)
        #expect(output.results.first?.failedFields == ["section"])
    }

    @Test func subtaskArgumentsAcceptTextAndObjects() throws {
        #expect(try ReminderSubtaskDraft.parse("Call back").title == "Call back")
        let draft = try ReminderSubtaskDraft.parse(
            #"{"title":"File","notes":"Blue copy","due":"tomorrow","flagged":false,"tags":["office"]}"#
        )
        #expect(draft.title == "File" && draft.notes == "Blue copy" && draft.due == "tomorrow")
        #expect(draft.flagged == false && draft.tags == ["office"])
        #expect(try ReminderSubtaskDraft.parse(#"{"title":"Plain"}"#).tags.isEmpty)
        #expect(throws: SmithError.self) { try ReminderSubtaskDraft.parse(#"{"title":"Parent","subtasks":[]}"#) }
    }

    @Test func destructiveGroupDeletionRequiresForceEvenInPreview() async throws {
        let service = RemindersWriteService(publicStore: FakePublicRemindersStore(),
                                            privateStore: FakePrivateRemindersStore())
        await #expect(throws: SmithError.self) {
            _ = try await service.deleteGroup(target: "Work", deleteLists: true, dryRun: true)
        }
        let kept = try await service.deleteGroup(target: "Work", dryRun: true)
        #expect(kept.results.first?.id == "GRP-1" && kept.results.first?.dryRun == true)
    }

    @Test func templateApplyResolvesNameAndReturnsDestinationID() async throws {
        let service = RemindersWriteService(publicStore: FakePublicRemindersStore(),
                                            privateStore: FakePrivateRemindersStore())
        let result = try await service.applyTemplate(target: "Release Checklist", newListTitle: "Next release")
        #expect(result.results.first?.id == "LIST-FROM-TPL" && result.results.first?.title == "Next release")
    }

    @Test func smartListDateRangeUsesNativeDayMonthYear() throws {
        let encoded = try SmartListFilterCodec.encode(.init(dateFrom: "2026-12-04", dateTo: "2026-12-09"))
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: [String: [String]]])
        #expect(json["date"]?["dateRange"] == ["04-12-2026", "09-12-2026"])
    }

    @Test(arguments: [
        "https://[::ffff:127.0.0.1]/", "http://x.localhost./", "https://198.51.100.3/",
        "http://0x7f000001/", "http://100.64.1.2/", "https://user@public.example/",
        "custombad://payload", "gopher://legacy.example/"
    ])
    func privateURLsAreRejected(_ raw: String) {
        #expect(throws: SmithError.self) { _ = try ReminderURLValidator.validate(raw) }
    }

    @Test func phase0RejectsInvalidURLAndSmartListFilterBeforePermissionCheck() async throws {
        let publicStore = FakePublicRemindersStore()
        publicStore.status = .notDetermined
        let service = RemindersWriteService(publicStore: publicStore, privateStore: FakePrivateRemindersStore())
        await #expect {
            _ = try await service.create(.init(title: "Test", urls: ["file:///etc/passwd"]))
        } throws: { ($0 as? SmithError)?.exitCode == .usageError }
        await #expect {
            _ = try await service.createSmartList(
                title: "Test", filter: .init(includeLists: ["A", "B"])
            )
        } throws: { ($0 as? SmithError)?.exitCode == .usageError }
        let richChild = try ReminderSubtaskDraft.parse(#"{"title":"Child","priority":"high"}"#)
        #expect(richChild.priority == "high")
    }

    @Test func privateDryRunChangesCaseInsensitiveTagsAndTriggerPreservation() async throws {
        let publicStore = FakePublicRemindersStore()
        let spy = TriggerPreservingPrivateSpy()
        let service = RemindersWriteService(
            publicStore: publicStore,
            privateStore: spy,
            config: .init(excludeLists: ["Hidden Vault"])
        )

        let preview = try await service.update(.init(targetId: item, addTags: ["ops"], dryRun: true))
        let tagDiff = try #require(preview.results.first?.changes?.first { $0.field == "tags" })
        #expect(tagDiff.before == "Work" && tagDiff.after == "Work, ops")

        let failingPrivate = FakePrivateRemindersStore()
        failingPrivate.failMutationError = SmithError(
            code: "save_failed", message: "Simulated Phase 2 error", exitCode: .runtimeOrUncertainFailure
        )
        let compoundUncertain = try await RemindersWriteService(
            publicStore: FakePublicRemindersStore(), privateStore: failingPrivate
        ).create(.init(title: "Disjoint check", list: "Studio Ops", tags: ["launch"]))
        let uncertainReceipt = try #require(compoundUncertain.results.first)
        #expect(uncertainReceipt.committedFields.contains("title"))
        #expect(!uncertainReceipt.committedFields.contains("tags"))
        #expect(uncertainReceipt.failedFields == ["tags"])

        await #expect {
            _ = try await service.restore(
                id: "99999999-9999-4999-8999-000000000000", toList: "Studio Ops", dryRun: true
            )
        } throws: { ($0 as? SmithError)?.exitCode == .notFound }

        await #expect {
            _ = try await service.restore(
                id: "88888888-8888-4888-8888-888888888888", toList: "Studio Ops", dryRun: false
            )
        } throws: { ($0 as? SmithError)?.exitCode == .permissionOrGuardBlocked }

        await #expect {
            _ = try await service.move(.init(targetId: item, toList: "Studio Ops", dryRun: true))
        } throws: { ($0 as? SmithError)?.code == "same_list_move" }

        let removeLower = try await service.update(.init(targetId: item, removeTags: ["work"]))
        #expect(removeLower.resolvedExitCode == .success && removeLower.results.first?.reminder?.tags == nil)

        spy.degradeTriggersOnPublicSave = true
        let rescheduled = try await service.update(.init(targetId: item, due: "2026-12-06 10:00"))
        #expect(rescheduled.resolvedExitCode == .success)
        #expect(spy.appliedPlan?.restoreEarlyReminders == [
            ReminderEarlyAlertRecord(unit: "day", value: 1, label: "1d"),
            ReminderEarlyAlertRecord(unit: "hour", value: 2, label: "+2h")
        ])
        #expect(spy.appliedPlan?.messagingPhones == ["+14155550199"])
        #expect(spy.appliedPlan?.messagingEmails == ["alex@example.com"])
    }

    @Test func roundThreeGuardsUncertainReadbackSplitIdentityAndAllowlistRestore() async throws {
        let publicStore = FakePublicRemindersStore()
        let spy = TriggerPreservingPrivateSpy()
        let service = RemindersWriteService(
            publicStore: publicStore, privateStore: spy, config: .init(lists: ["Studio Ops"])
        )
        #expect(throws: SmithError.self) {
            _ = try RecurrenceBuilder.parse("daily tue", until: nil, count: nil, timeZone: .gmt)
        }
        let loc = ReminderLocationInput(title: "HQ", latitude: 37.7, longitude: -122.4)
        await #expect {
            _ = try await service.update(.init(targetId: item, clearAlarms: true, location: loc))
        } throws: { ($0 as? SmithError)?.code == "conflicting_flags" }
        await #expect {
            _ = try await service.delete(targets: [item], matchTitle: "Send draft")
        } throws: { ($0 as? SmithError)?.code == "conflicting_flags" }
        await #expect {
            _ = try await service.update(.init(targetId: item, matchTitle: "Send draft", newTitle: "New"))
        } throws: { ($0 as? SmithError)?.code == "conflicting_flags" }

        let tagPreview = try await service.update(
            .init(targetId: item, addTags: ["extra"], replaceTags: ["fresh"], dryRun: true)
        )
        #expect(tagPreview.results.first?.changes?.first { $0.field == "tags" }?.after == "fresh, extra")
        let listOut = try await service.updateList(target: "Studio Ops", appearance: .init(emblem: "work1"))
        #expect(listOut.results.first?.changes?.first { $0.field == "emblem" }?.after == "work1")
        await #expect {
            _ = try await service.restore(id: "77777777-7777-4777-8777-777777777777", toList: "Studio Ops")
        } throws: { ($0 as? SmithError)?.exitCode == .permissionOrGuardBlocked }

        spy.splitNativeId = "CCCCCCCC-0000-4000-8000-000000000010"
        spy.splitAliasId = item
        let splitUpdate = try await service.update(
            .init(targetId: "CCCCCCCC-0000-4000-8000-000000000010", newTitle: "Via Canonical UUID")
        )
        #expect(splitUpdate.resolvedExitCode == .success)
        #expect(splitUpdate.results.first?.id == "CCCCCCCC-0000-4000-8000-000000000010")

        let unverifiedOut = try await RemindersWriteService(
            publicStore: UnverifiedPublicStoreWrapper(base: publicStore),
            privateStore: spy, config: .init(lists: ["Studio Ops"])
        ).update(.init(targetId: item, due: "2026-12-09"))
        let unverifiedReceipt = try #require(unverifiedOut.results.first)
        #expect(unverifiedOut.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(unverifiedReceipt.committedFields.isEmpty && unverifiedReceipt.failedFields == ["due"])
    }
}

private struct UnverifiedPublicStoreWrapper: RemindersPublicStore, @unchecked Sendable {
    let base: FakePublicRemindersStore
    func authorizationStatus() -> RemindersAccessStatus { base.authorizationStatus() }
    func lists() throws -> [ReminderListRecord] { try base.lists() }
    func reminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        try base.reminders(includeCompleted: includeCompleted)
    }
    func createReminder(_ draft: PublicReminderWriteSpec) throws -> ReminderRecord { try base.createReminder(draft) }
    func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord {
        throw SmithError(code: "reminder_save_unverified", message: "due date differed on readback",
                          exitCode: .runtimeOrUncertainFailure, retrySafe: false,
                          nextCommand: "cobble reminders get \(id)")
    }
    func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        try base.setCompleted(id: id, completed: completed)
    }
    func deleteReminder(id: String) throws { try base.deleteReminder(id: id) }
    func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord {
        try base.moveReminderInPlace(id: id, toListId: toListId)
    }
    func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord {
        try base.createList(title: title, account: account, color: color)
    }
    func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord {
        try base.updateList(id: id, title: title, color: color)
    }
    func deleteList(id: String) throws { try base.deleteList(id: id) }
}

private final class TriggerPreservingPrivateSpy: RemindersPrivateStore, @unchecked Sendable {
    var degradeTriggersOnPublicSave = false { didSet { detailsReadCount = 0 } }
    var splitNativeId: String?
    var splitAliasId: String?
    var appliedPlan: PrivateReminderMutationPlan?
    private var detailsReadCount = 0

    func preflightCapabilities(_ required: ReminderKitCapabilities) throws {}

    func resolveCanonicalAndAliasIds(_ rawId: String, listId: String?) throws -> (nativeId: String, aliasId: String?)? {
        if let native = splitNativeId, let alias = splitAliasId,
           rawId.caseInsensitiveCompare(native) == .orderedSame
            || rawId.caseInsensitiveCompare(alias) == .orderedSame {
            return (native, alias)
        }
        return (rawId, nil)
    }

    func deletedReminders() throws -> [DeletedReminderRecord] {
        [
            DeletedReminderRecord(
                id: "88888888-8888-4888-8888-888888888888", title: "Blocked Trash", listTitle: "Hidden Vault"
            ),
            DeletedReminderRecord(
                id: "77777777-7777-4777-8777-777777777777", title: "Unknown Origin Trash"
            )
        ]
    }

    func reminderDetails(_ item: ReminderRecord) throws -> ReminderRecord {
        detailsReadCount += 1
        let resolvedId = splitNativeId ?? item.id
        if degradeTriggersOnPublicSave && detailsReadCount > 1 {
            return ReminderRecord(
                id: resolvedId, title: item.title, listId: item.listId, listTitle: item.listTitle,
                dueDate: item.dueDate, tags: ["Work"],
                earlyReminders: [ReminderEarlyAlertRecord(unit: "hour", value: 1, label: "1h")],
                messagingHandles: ["alex@example.com"]
            )
        }
        return ReminderRecord(
            id: resolvedId, title: item.title, listId: item.listId, listTitle: item.listTitle,
            dueDate: item.dueDate, tags: ["Work"],
            earlyReminders: [
                ReminderEarlyAlertRecord(unit: "day", value: 1, label: "1d"),
                ReminderEarlyAlertRecord(unit: "hour", value: 2, label: "+2h")
            ],
            messagingHandles: ["+14155550199", "alex@example.com"]
        )
    }

    func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord {
        appliedPlan = plan
        let keptTags = ["Work"].filter { existing in
            !plan.removeTags.contains { $0.caseInsensitiveCompare(existing) == .orderedSame }
        } + plan.addTags
        let restoredAlerts: [ReminderEarlyAlertRecord]
        if !plan.restoreEarlyReminders.isEmpty {
            restoredAlerts = plan.restoreEarlyReminders
        } else if let early = plan.earlyReminder {
            restoredAlerts = [ReminderEarlyAlertRecord(unit: "day", value: 1, label: early)]
        } else {
            restoredAlerts = []
        }
        return ReminderRecord(
            id: splitNativeId ?? plan.reminderId, title: "Updated", listId: plan.listId, listTitle: "Studio Ops",
            dueDate: "2026-12-06T10:00:00Z", tags: keptTags,
            earlyReminders: restoredAlerts,
            messagingHandles: plan.messagingPhones + plan.messagingEmails
        )
    }

    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String] { [id] }
    func cloneReminderTree(id: String, fromListId: String, toListId: String) throws
        -> (newId: String, subtaskMap: [String: String]) { (id, [:]) }
    func sharees(listId: String) throws -> [ReminderShareeRecord] { [] }
    func sections(listId: String) throws -> [ReminderSectionSummary] { [] }
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary {
        .init(id: "S1", title: title, listId: listId)
    }
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary {
        .init(id: id, title: title, listId: listId)
    }
    func deleteSection(id: String, listId: String) throws {}
    func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws
        -> [ReminderSectionSummary] { [] }
    func updateListAppearance(id: String, title: String?, appearance: ReminderListAppearanceInput) throws
        -> ReminderListRecord { .init(id: id, title: title ?? "Ops") }
    func setListPinned(id: String, pinned: Bool) throws {}
    func groups() throws -> [ReminderGroupRecord] { [] }
    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord {
        .init(id: "G1", title: title)
    }
    func renameGroup(id: String, title: String) throws -> ReminderGroupRecord { .init(id: id, title: title) }
    func setListGroup(listId: String, groupId: String?) throws {}
    func reorderGroupChildLists(groupId: String, orderedListIds: [String]) throws -> ReminderGroupRecord {
        .init(id: groupId, title: "G", childListIds: orderedListIds)
    }
    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws
        -> [ReminderGroupRecord] { [] }
    func deleteGroup(id: String, deleteLists: Bool) throws {}
    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)] { [] }
    func createSmartList(title: String, account: String?, filterData: Data,
                         appearance: ReminderListAppearanceInput?) throws -> ReminderSmartListRecord {
        .init(id: "SL1", title: title, kind: "custom", smartListType: "custom")
    }
    func updateSmartList(id: String, title: String?, filterData: Data?,
                         appearance: ReminderListAppearanceInput?) throws -> ReminderSmartListRecord {
        .init(id: id, title: title ?? "SL", kind: "custom", smartListType: "custom")
    }
    func deleteSmartList(id: String) throws {}
    func setSmartListPinned(id: String, pinned: Bool) throws {}
    func templates() throws -> [ReminderTemplateRecord] { [] }
    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord {
        .init(id: "T1", title: title)
    }
    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord {
        .init(id: "L1", title: newListTitle)
    }
    func deleteTemplate(id: String) throws {}
    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord {
        .init(id: id, title: "Restored", listId: toListId, listTitle: "Studio Ops")
    }
}
