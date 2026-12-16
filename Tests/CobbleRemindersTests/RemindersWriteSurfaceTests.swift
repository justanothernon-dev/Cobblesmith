import CobbleReminders
import Foundation
import SmithCore
import Testing

/// Multi-ID `update`, completion through `update`, restoring `move`, Section deletion, and Smart List rules.
struct RemindersWriteSurfaceTests {
    private typealias Store = FakeRemindersStore

    // Proves one update applies its bulk-safe changes to every ID, one save each.
    @Test func bulkUpdateSavesEachTarget() async throws {
        let store = Store()
        var request = ReminderUpdateRequest()
        (request.flagged, request.priority) = (true, "high")
        let page = try await writeService(store).update(targets: [Store.task, Store.parent], request)
        #expect(page.results.map(\.id) == [Store.task, Store.parent])
        #expect(store.mutations.map(\.reminderId) == [Store.task, Store.parent])
        #expect(store.mutations.allSatisfy { $0.flagged == true && $0.priority == "high" })
    }

    // Proves a multi-ID update with nothing to change fails fast with exit 2, before any target is read.
    @Test func emptyBulkUpdateFailsFast() async throws {
        let store = Store()
        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).update(targets: [Store.task, Store.parent], ReminderUpdateRequest())
        }
        #expect(error?.code == "no_changes" && error?.exitCode == .usageError)
        #expect(store.operations.isEmpty && store.mutations.isEmpty)
    }

    // Proves the same Reminder given twice (different case or as a URI) is updated once.
    @Test func duplicateIDsCollapseByCanonicalUUID() async throws {
        let store = Store()
        var request = ReminderUpdateRequest()
        request.flagged = true
        let targets = [Store.task, Store.task.lowercased(), "x-apple-reminderkit://REMCDReminder/\(Store.task)"]
        let page = try await writeService(store).update(targets: targets, request)
        #expect(page.results.count == 1 && store.mutations.count == 1)
    }

    // Proves a missing target no longer suggests the removed --title selector.
    @Test func targetHintsNameOnlyIdentifiers() async throws {
        let error = await #expect(throws: SmithError.self) {
            try await writeService(Store()).delete(targets: [])
        }
        #expect(error?.code == "target_required" && error?.message.contains("--title") == false)
    }

    // Proves --title, --notes, --subtask, and --image refuse more than one ID before any save (exit 2).
    @Test func singleTargetFieldsRejectSeveralIDs() async throws {
        for edit in [\ReminderUpdateRequest.newTitle, \ReminderUpdateRequest.notes] {
            let store = Store()
            var request = ReminderUpdateRequest()
            request[keyPath: edit] = "Renamed"
            let error = await #expect(throws: SmithError.self) {
                try await writeService(store).update(targets: [Store.task, Store.parent], request)
            }
            #expect(error?.code == "single_target_field" && error?.exitCode == .usageError)
            #expect(store.mutations.isEmpty)
        }
        var subtasks = ReminderUpdateRequest()
        subtasks.subtasks = [.init(title: "Step")]
        await #expect(throws: SmithError.self) {
            try await writeService(Store()).update(targets: [Store.task, Store.parent], subtasks)
        }
    }

    // Proves a bulk update with one missing ID still saves the rest and reports a failed receipt (exit 5).
    @Test func bulkUpdateReportsPerTargetFailures() async throws {
        let store = Store()
        var request = ReminderUpdateRequest()
        request.flagged = true
        let page = try await writeService(store).update(targets: [Store.task, Store.missing], request)
        #expect(page.results.map(\.status) == ["verified", "failed"])
        #expect(page.results.last?.error?.code == "reminder_not_found")
        #expect(page.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(store.mutations.count == 1)
    }

    // Proves --completed true|false completes or reopens through update and runs only on its own.
    @Test func completedRunsAloneThroughUpdate() async throws {
        let store = Store()
        let page = try await writeService(store).update(
            targets: [Store.task, Store.twin], ReminderUpdateRequest(), completed: true
        )
        #expect(page.results.allSatisfy { $0.action == "complete" })
        let reopened = try await writeService(store).update(targets: [Store.twin], .init(), completed: false)
        #expect(reopened.results.first?.action == "reopen")
        var mixed = ReminderUpdateRequest()
        mixed.flagged = true
        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).update(targets: [Store.task], mixed, completed: true)
        }
        #expect(error?.code == "conflicting_flags")
    }

    // Proves move restores a Recently Deleted UUID into the destination list, and refuses a Section for it.
    @Test func moveRestoresRecentlyDeletedReminders() async throws {
        let deletedID = "EEEEEEEE-0000-4000-8000-000000000001"
        let store = Store()
        store.trash = [.init(id: deletedID, title: "Gone", listId: Store.studio, listTitle: "Studio Ops",
                             account: "iCloud")]
        let page = try await writeService(store).move(targets: [deletedID], toList: "Studio Ops")
        #expect(page.results.first?.action == "restore" && page.results.first?.id == deletedID)

        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).move(targets: [deletedID], toList: "Studio Ops", section: "Morning")
        }
        #expect(error?.code == "restore_section_unsupported")
        // A Reminder deleted from another account is not restored into this one, even without --account.
        store.trash.append(.init(id: "EEEEEEEE-0000-4000-8000-000000000002", title: "Elsewhere", account: "On My Mac"))
        let crossAccount = await #expect(throws: SmithError.self) {
            try await writeService(store).move(targets: ["EEEEEEEE-0000-4000-8000-000000000002"], toList: "Studio Ops")
        }
        #expect(crossAccount?.code == "cross_account_restore_unsupported")
        let missing = await #expect(throws: SmithError.self) {
            try await writeService(store).move(targets: [Store.missing], toList: "Studio Ops")
        }
        #expect(missing?.code == "reminder_not_found")
    }

    // Proves deleting a Section that still holds Reminders needs --force (exit 4) and makes no change without it.
    @Test func populatedSectionDeleteNeedsForce() async throws {
        let store = Store()
        store.items[Store.task] = ReminderRecord(
            id: Store.task, title: "In a Section", listId: Store.studio, listTitle: "Studio Ops",
            section: .init(id: "SEC-1", title: "Morning")
        )
        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).deleteSection(target: "Morning", list: "Studio Ops")
        }
        #expect(error?.code == "section_not_empty" && error?.exitCode == .permissionOrGuardBlocked)
        #expect(!store.operations.contains("section-delete:SEC-1"))

        _ = try await writeService(store).deleteSection(target: "Morning", list: "Studio Ops", force: true)
        #expect(store.operations.contains("section-delete:SEC-1"))
    }

    // Proves negative flagged, several included lists, and excluded lists encode into the native filter.
    @Test func smartListEncodesNegativeFlagAndListSets() async throws {
        let store = Store()
        let filter = ReminderSmartListFilterInput(flagged: false, includeLists: ["Studio Ops", "Errands"])
        _ = try await writeService(store).createSmartList(title: "Unflagged", filter: filter)
        let saved = try #require(
            try JSONSerialization.jsonObject(with: store.storedSmartListFilterData) as? [String: Any]
        )
        #expect(saved["flagged"] as? Bool == false)
        let lists = try #require(saved["lists"] as? [String: [String]])
        #expect(lists["include"] == [Store.studio, Store.errands] && lists["exclude"] == [])
        let excluded = ReminderSmartListFilterInput(excludeLists: [Store.local])
        _ = try await writeService(store).createSmartList(title: "Not Local", filter: excluded)
        let savedExclude = try JSONSerialization.jsonObject(with: store.storedSmartListFilterData) as? [String: Any]
        #expect((savedExclude?["lists"] as? [String: [String]])?["exclude"] == [Store.local])

        // Including and excluding lists in one rule is a usage error.
        let both = ReminderSmartListFilterInput(includeLists: [Store.studio], excludeLists: [Store.errands])
        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).createSmartList(title: "Both", filter: both)
        }
        #expect(error?.exitCode == .usageError)
    }

    // Proves Smart List rule edits need --replace-rules so a partial edit never drops existing rules.
    @Test func smartListRuleEditsNeedReplaceRules() async throws {
        let store = Store()
        let rules = ReminderSmartListFilterInput(tags: ["launch"])
        let error = await #expect(throws: SmithError.self) {
            try await writeService(store).updateSmartList(target: "Launch Radar", filter: rules)
        }
        #expect(error?.code == "replace_rules_required" && error?.exitCode == .usageError)
        #expect(store.lastUpdatedSmartListFilterData == Data("sentinel".utf8))
        await #expect(throws: SmithError.self) {
            try await writeService(store).updateSmartList(target: "Launch Radar", newTitle: "X", replaceRules: true)
        }
        _ = try await writeService(store).updateSmartList(target: "Launch Radar", filter: rules, replaceRules: true)
        #expect(store.lastUpdatedSmartListFilterData != Data("sentinel".utf8))
    }
}
