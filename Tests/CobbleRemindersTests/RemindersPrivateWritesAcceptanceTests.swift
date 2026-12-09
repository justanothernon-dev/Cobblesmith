@testable import CobbleReminders
import Foundation
import SmithCore
import Testing

struct RemindersPrivateWritesAcceptanceTests {
    private typealias Store = FakeRemindersStore

    @Test(arguments: [false, true])
    func compoundCreateUsesOneMutationAndReturnsOneVerifiedReadback(allDay: Bool) async throws {
        let store = Store()
        let imageURL = try Self.fixturePNG()
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let due = allDay ? "2026-12-04" : "2026-12-04T15:00:00Z"
        let start = allDay ? "2026-12-03" : "2026-12-03T10:00:00Z"
        let child = ReminderSubtaskDraft(title: "Print labels", due: "2026-12-04")
        let links = ["https://intranet.local/doc", "http://localhost:3000", "obsidian://open?vault=x"]
        let request = Self.compoundRequest(imageURL: imageURL, due: due, start: start, child: child, links: links)

        let saved = ReminderRecord(
            id: Store.created, title: "Prep supplies", listId: Store.studio, listTitle: "Studio Ops", account: "iCloud",
            section: .init(id: "SEC-1", title: "Morning", listId: Store.studio),
            dueDate: due, startDate: start, allDay: allDay, priority: "high", flagged: true, urgent: true,
            notes: "Bring paper", richLinks: links, tags: ["ops"],
            subtasks: [.init(id: Store.child, title: child.title)],
            openSubtaskCount: 1, earlyReminders: [.init(unit: "hour", value: 1, label: "1 hour before")],
            alarms: [
                .init(kind: "absolute", absoluteDate: "2026-12-04T14:00:00Z"),
                .init(kind: "relative", relativeOffsetSeconds: -900),
                .init(kind: "location", locationTitle: "Depot", latitude: 40.75, longitude: -73.98,
                      radiusMeters: 125.5, proximity: "arriving")
            ],
            recurrence: .init(frequency: "weekly", count: request.recurrenceCount, endDate: request.recurrenceUntil),
            messagingHandles: ["+14155550199"],
            attachments: [.init(kind: "image", uti: "public.png", width: 1, height: 1)]
        )
        store.readback = saved
        let output = try await writeService(store).create(request)
        let receipt = try #require(output.results.first)
        #expect(output.results.count == 1 && receipt.status == "verified" && receipt.id == Store.created)
        #expect(receipt.listTitle == "Studio Ops" && receipt.account == "iCloud" && receipt.reminder == saved)
        #expect(store.mutations.count == 1)
        let spec = try #require(store.mutations.first)
        #expect(spec.reminderId == nil && spec.listId == Store.studio && spec.title == saved.title)
        #expect(spec.notes == "Bring paper" && spec.priority == "high")
        #expect(spec.due?.formatted == due && spec.start?.formatted == start && spec.due?.isAllDay == allDay)
        #expect(spec.replaceDateAlarms == saved.alarms.map { Array($0.prefix(2)) })
        #expect(spec.replaceLocationAlarm == saved.alarms?.last)
        #expect(spec.recurrence == saved.recurrence && spec.earlyReminder == "1h")
        #expect(spec.flagged == true && spec.urgent == true && spec.addTags == ["ops"] && spec.sectionId == "SEC-1")
        #expect(spec.messagingPhones == ["+14155550199"] && spec.addURLs == links)
        #expect(spec.images.map(\.uti) == ["public.png"] && spec.images.map(\.width) == [1])
        #expect(spec.subtasks == [child] && spec.childDueComponents.first.flatMap { $0 }?.day == 4)
        let native = spec.crk
        #expect(native.images?.count == 1 && native.subtasksToCreate?.count == 1)
        #expect(native.targetSectionUUID == "SEC-1" && native.earlyReminderToken == "1h")
    }

    @Test(arguments: [Store.task, Store.parent, Store.child])
    func sameAccountMoveKeepsIDsInOneMutation(id: String) async throws {
        let store = Store()
        let open = ReminderSubtaskSummary(id: Store.child, title: "Child step")
        let done = ReminderSubtaskSummary(id: Store.twin, title: "Checked", completed: true)
        let children = id == Store.parent ? [open, done] : []
        if id == Store.parent {
            store.items[id] = .init(id: id, title: "Parent task", listId: Store.studio, listTitle: "Studio Ops",
                                    subtasks: children, openSubtaskCount: 1)
            store.items[done.id] = .init(
                id: done.id, title: done.title, listId: Store.studio, listTitle: "Studio Ops",
                parentId: id, completed: true
            )
        }
        let before = try #require(store.items[id])
        let section = id == Store.parent ? "Morning" : nil
        let destination = FakeRemindersStore.errands
        store.readback = .init(
            id: id, title: "Moved", listId: destination, listTitle: "Errands", account: "iCloud",
            section: section.map { .init(id: "SEC-1", title: $0, listId: destination) }, subtasks: children
        )
        let result = try await writeService(store).move(.init(
            targetId: id, toList: "Errands", toAccount: "ICLOUD", toSection: section
        ))
        let record = try #require(result.results.first?.reminder)
        #expect(record.id == id && record.listId == destination && record.parentId == nil)
        #expect(record.subtasks ?? [] == before.subtasks ?? [])
        if id == Store.child { #expect(before.parentId == Store.parent) }
        #expect(record.section?.id == (section == nil ? nil : "SEC-1"))
        #expect(store.mutations.count == 1)
        let spec = try #require(store.mutations.first)
        #expect(spec.reminderId == id && spec.listId == Store.studio && spec.reparentToListId == destination)
        #expect(spec.sectionId == record.section?.id)
    }

    @Test(arguments: [false, true])
    func sharedMoveHonorsAccountCapability(supported: Bool) async throws {
        let store = Store(supportsMoveAcrossSharedLists: supported)
        let service = writeService(store)
        let request = ReminderMoveRequest(targetId: Store.task, toList: "Shared Crew")
        if supported {
            let moved = try await service.move(request)
            #expect(moved.results.first?.id == Store.task && moved.results.first?.listId == Store.shared)
            #expect(store.mutations.map(\.reparentToListId) == [Store.shared])
        } else {
            await reminderError("shared_list_move_unsupported", .usageError) { _ = try await service.move(request) }
            #expect(store.mutations.isEmpty)
        }
    }

    @Test func crossAccountMoveFailsBeforeCommit() async {
        let store = Store(supportsMoveAcrossSharedLists: true)
        await reminderError("cross_account_move_unsupported", .usageError) {
            _ = try await writeService(store).move(.init(targetId: Store.task, toList: "Local Scratch"))
        }
        #expect(store.mutations.isEmpty)
    }

    @Test func emptyChildListStillRequiresForceWhenDeletingGroupAndLists() async throws {
        let store = Store()
        store.items.removeAll()
        let service = writeService(store)
        await reminderError("force_required", .permissionOrGuardBlocked) {
            _ = try await service.deleteGroup(target: "Work", deleteLists: true)
        }
        #expect(store.operations.isEmpty)
        let deleted = try await service.deleteGroup(target: "Work", deleteLists: true, force: true)
        #expect(deleted.results.first?.id == "GRP-1" && deleted.results.first?.deleted == true)
        #expect(store.operations == ["delete-group:GRP-1:true"])
        #expect(store.storedLists.contains { $0.id == Store.errands } == false)
    }

    @Test func groupCRUDReturnsVerifiedOrderAndCanKeepTheChildLists() async throws {
        let store = Store()
        let service = writeService(store)
        let created = try await service.createGroup(title: "Release prep", account: "ICLOUD", lists: [
            "Studio Ops", "Errands"
        ])
        #expect(created.results.first?.orderedIds == [Store.studio, Store.errands])
        let changed = try await service.updateGroup(
            target: "Release prep", newTitle: "Operations", orderedLists: ["Errands", "Studio Ops"]
        )
        #expect(changed.results.first?.title == "Operations")
        #expect(changed.results.first?.orderedIds == [Store.errands, Store.studio])
        let deleted = try await service.deleteGroup(target: "Operations")
        #expect(deleted.results.first?.id == "GRP-NEW" && deleted.results.first?.deleted == true)
        #expect(store.operations.filter { $0.contains("group") } == [
            "create-group", "update-group:GRP-NEW", "delete-group:GRP-NEW:false"
        ])
        #expect(store.storedLists.count == 4 && store.storedGroups.map(\.id) == ["GRP-1"])
    }

    @Test func smartListAndTemplateWritesStillWork() async throws {
        let store = Store()
        let service = writeService(store)
        let smart = try await service.createSmartList(title: "Radar", filter: .init(flagged: true))
        #expect(smart.results.first?.id == "SL-NEW")
        let filter = store.storedSmartListFilterData
        let renamed = try await service.updateSmartList(target: "SL-1", newTitle: "Renamed Radar")
        #expect(renamed.results.first?.title == "Renamed Radar" && store.lastUpdatedSmartListFilterData == nil)
        #expect(store.storedSmartListFilterData == filter)
        _ = try await service.setSmartListPinned(target: "SL-1", pinned: true)
        _ = try await service.deleteSmartList(target: "SL-1")
        let template = try await service.createTemplate(title: "Release", fromList: "Studio Ops", account: "ICLOUD")
        #expect(template.results.first?.id == "TPL-NEW")
        let applied = try await service.applyTemplate(target: "Release Checklist", newListTitle: "Next Release")
        #expect(applied.results.first?.id == "LIST-FROM-TPL" && applied.results.first?.title == "Next Release")
        _ = try await service.deleteTemplate(target: "TPL-1")
        #expect(store.operations.suffix(1) == ["delete-template:TPL-1"])
        #expect(store.operations.contains("pin-smart-list:SL-1:true"))
        #expect(store.operations.contains("delete-smart-list:SL-1"))
    }

    private static func compoundRequest(
        imageURL: URL, due: String, start: String, child: ReminderSubtaskDraft, links: [String]
    ) -> ReminderCreateRequest {
        var request = ReminderCreateRequest(title: "Prep supplies")
        request.list = "Studio Ops"
        request.notes = "Bring paper"
        request.due = due
        request.start = start
        request.priority = "high"
        request.alarms = ["2026-12-04T14:00:00Z", "-15m"]
        request.location = .init(title: "Depot", latitude: 40.75, longitude: -73.98, radiusMeters: 125.5)
        request.recurrence = "weekly"
        request.recurrenceCount = due.hasSuffix("Z") ? 4 : nil
        request.recurrenceUntil = due.hasSuffix("Z") ? nil : "2027-01-01"
        request.earlyReminder = "1h"
        request.flagged = true
        request.urgent = true
        request.tags = ["ops"]
        request.section = "Morning"
        request.messagingContact = "+14155550199"
        request.urls = links
        request.imagePaths = [imageURL.path]
        request.subtasks = [child]
        return request
    }

    private static func fixturePNG() throws -> URL {
        let image = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a0uoAAAAASUVORK5CYII="
        ))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try image.write(to: url)
        return url
    }
}
