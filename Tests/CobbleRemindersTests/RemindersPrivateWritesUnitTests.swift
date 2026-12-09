@testable import CobbleReminders
import Foundation
import SmithCore
import Testing

struct RemindersPrivateWritesUnitTests {
    @Test(arguments: [
        "http://localhost:3000", "http://localhost:3000/task", "https://intranet.local/doc",
        "http://192.168.1.10/router", "https://fixture.invalid/doc",
        "obsidian://open?vault=x", "applenotes://note/123",
        "message://%3Cfixture@example.com%3E"
    ])
    func localAndAppLinksReachTheMutationUnchanged(_ url: String) async throws {
        let store = FakeRemindersStore()
        var request = ReminderCreateRequest(title: "Linked task")
        request.urls = [url]
        request.notes = "Keep the note"
        _ = try await writeService(store).create(request)
        #expect(store.mutations.first?.crk.richURLsToAdd == [url])
        #expect(store.mutations.first?.notes == "Keep the note")
    }

    @Test(arguments: ["javascript:alert(1)", "file:///etc/passwd", "https://", "not a URI", "https://host/a b"])
    func invalidLinksFailBeforeAccessOrStoreLookup(_ url: String) async {
        let store = FakeRemindersStore()
        var request = ReminderCreateRequest(title: "Invalid link")
        request.urls = [url]
        await reminderError("invalid_url", .usageError) {
            _ = try await writeService(store, access: .denied).create(request)
        }
        #expect(store.operations.isEmpty && store.mutations.isEmpty)
    }

    @Test func tagOperationsSendExactDiffAndOnlyClearTagsSetsClearAll() async throws {
        let store = FakeRemindersStore()
        let service = writeService(store)
        var update = ReminderUpdateRequest(targetId: FakeRemindersStore.task)
        update.removeTags = ["#remove"]
        _ = try await service.update(update)
        update.removeTags = []
        update.replaceTags = ["#Keep", "fresh"]
        _ = try await service.update(update)
        update.replaceTags = nil
        update.clearTags = true
        _ = try await service.update(update)
        let native = store.mutations.map(\.crk)
        #expect(native.count == 3)
        let removal = try #require(native.first)
        #expect(removal.tagsToRemove == ["remove"] && removal.replaceAllTags == nil && !removal.clearAllTags)
        let replacement = try #require(native.dropFirst().first)
        #expect(replacement.replaceAllTags == ["Keep", "fresh"] && (replacement.tagsToRemove ?? []).isEmpty)
        #expect(!replacement.clearAllTags && (replacement.tagsToAdd ?? []).isEmpty)
        #expect(native.last?.clearAllTags == true && native.last?.replaceAllTags == nil)
    }

    @Test func subtaskCannotParentAnotherSubtask() async {
        let store = FakeRemindersStore()
        await reminderError("subtask_depth", .usageError) {
            _ = try await writeService(store).create(.init(title: "Grandchild", parentId: FakeRemindersStore.child))
        }
        #expect(store.mutations.isEmpty)
    }

    @Test func earlyReminderRequiresDueDate() async {
        let store = FakeRemindersStore()
        var request = ReminderCreateRequest(title: "No due date")
        request.earlyReminder = "1d"
        await reminderError("invalid_early_reminder", .usageError) {
            _ = try await writeService(store).create(request)
        }
        #expect(store.mutations.isEmpty)
    }
}
