import Foundation
import GrannyCore
import GrannyReminders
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
        await #expect(throws: GrannyError.self) {
            _ = try await service.updateList(target: "Errands", newTitle: "Hidden")
        }
    }

    @Test func earlyReminderCannotSurviveClearingItsAnchor() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(publicStore: store, privateStore: FakePrivateRemindersStore())
        await #expect(throws: GrannyError.self) {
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
        #expect(item.flagged && item.tags == ["sample"] && item.listTitle == "Errands")
    }

    @Test func restrictedSourcesCannotBeDeletedOrCompleted() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(
            publicStore: store, privateStore: FakePrivateRemindersStore(),
            config: .init(lists: ["Errands"]))
        await #expect(throws: GrannyError.self) { _ = try await service.delete(targets: [item]) }
        await #expect(throws: GrannyError.self) {
            _ = try await service.setCompleted(targets: [item], completed: true)
        }
        #expect(store.items[item]?.completed == false)
    }

    @Test func manualOrderingIncludesVerifiedIDs() async throws {
        let service = RemindersWriteService(
            publicStore: FakePublicRemindersStore(),
            privateStore: FakePrivateRemindersStore())
        let result = try await service.reorder(.init(targetId: item, placement: .init(first: true)))
        #expect(result.results.first?.orderedIds == [item])
        await #expect(throws: GrannyError.self) {
            _ = try await service.reorder(.init(targetId: item, placement: .init(first: true, last: true)))
        }
    }

    @Test func mismatchedSectionReadbackReturnsUncertainAfterCreate() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(publicStore: store, privateStore: FakePrivateRemindersStore())
        let output = try await service.create(.init(title: "Sectioned", list: "Errands", section: "Morning"))
        #expect(store.createdCount == 1)
        #expect(output.exitCode == .runtimeOrUncertainFailure && output.results.first?.retrySafe == false)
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
        #expect(throws: GrannyError.self) { try ReminderSubtaskDraft.parse(#"{"title":"Parent","subtasks":[]}"#) }
    }

    @Test func destructiveGroupDeletionRequiresForceEvenInPreview() async throws {
        let service = RemindersWriteService(publicStore: FakePublicRemindersStore(),
                                            privateStore: FakePrivateRemindersStore())
        await #expect(throws: GrannyError.self) {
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
        "http://0x7f000001/", "http://100.64.1.2/", "https://user@public.example/"
    ])
    func privateURLsAreRejected(_ raw: String) {
        #expect(throws: GrannyError.self) { _ = try ReminderURLValidator.validate(raw) }
    }
}
