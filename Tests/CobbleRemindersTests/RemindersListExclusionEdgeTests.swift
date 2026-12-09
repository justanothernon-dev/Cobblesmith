import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders list exclusions fail closed for targeted writes and Recently Deleted")
struct RemindersListExclusionEdgeTests {
    private static let unknownOrigin = "77777777-7777-4777-8777-777777777777"
    private static let trash = [
        DeletedReminderRecord(id: "66666666-6666-4666-8666-666666666666", title: "Visible", listTitle: "Studio Ops"),
        DeletedReminderRecord(id: "88888888-8888-4888-8888-888888888888", title: "Hidden", listTitle: "Hidden Vault"),
        DeletedReminderRecord(
            id: unknownOrigin, title: "Unknown origin", listId: "99999999-9999-4999-8999-999999999999"
        )
    ]

    @Test func targetedWriteChecksTheJoinedListTitle() async {
        let store = FakeRemindersStore()
        let service = writeService(store, config: .init(excludeLists: ["Studio Ops"]))
        await reminderError("reminders_list_blocked", .permissionOrGuardBlocked) {
            _ = try await service.delete(targets: [FakeRemindersStore.child])
        }
        #expect(store.operations == ["reminder:\(FakeRemindersStore.child):-"])
    }

    @Test("Recently Deleted hides and refuses to restore items whose source list cannot be named under exclusions")
    func deletedItemsWithUnknownSourceListFailClosed() async throws {
        let config = CobbleRemindersConfig(excludeLists: ["Hidden Vault"])
        let reads = RemindersReadService(
            config: config, permissions: { (.denied, .granted) },
            deleted: { Self.trash }
        )
        #expect(try reads.deleted().results.map(\.title) == ["Visible"])

        let store = FakeRemindersStore()
        store.trash = Self.trash
        let writes = writeService(store, config: config)
        await #expect {
            _ = try await writes.restore(id: Self.unknownOrigin, toList: "Studio Ops")
        } throws: { ($0 as? SmithError)?.exitCode == .permissionOrGuardBlocked }
        let restored = try await writes.restore(id: "66666666-6666-4666-8666-666666666666", toList: "Studio Ops")
        #expect(restored.resolvedExitCode == .success)

        let unscoped = RemindersReadService(
            permissions: { (.denied, .granted) }, deleted: { Self.trash }
        )
        #expect(try unscoped.deleted().results.count == 3)
    }
}

extension RemindersListExclusionEdgeTests {
    @Test func recentlyDeletedCanReadReentrantlyOnTheRemindersActorWithoutFullDiskAccess() async throws {
        let actor = RemindersSerialActor()
        let service = RemindersReadService(
            actor: actor, permissions: { (.denied, .granted) }, deleted: { Self.trash }
        )
        let page = try await actor.runSynchronously { try service.deleted() }
        #expect(page.results == Self.trash && page.extras.fidelity == .reminderKitDeleted)
    }
}
