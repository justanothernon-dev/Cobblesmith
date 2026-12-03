import CReminderKit
import Foundation
import GrannyCore
import GrannyReminders
import Testing

@Suite("Reminders list exclusions fail closed for the smoke reaper and Recently Deleted")
struct RemindersListExclusionEdgeTests {
    private static let unknownOrigin = "77777777-7777-4777-8777-777777777777"
    private static let trash = [
        DeletedReminderRecord(id: "66666666-6666-4666-8666-666666666666", title: "Visible", listTitle: "Studio Ops"),
        DeletedReminderRecord(id: "88888888-8888-4888-8888-888888888888", title: "Hidden", listTitle: "Hidden Vault"),
        DeletedReminderRecord(
            id: unknownOrigin, title: "Unknown origin", listId: "99999999-9999-4999-8999-999999999999"
        )
    ]

    @Test("The smoke reaper leaves prefix-matching containers that the configured list scope excludes")
    func reaperHonorsExcludedLists() async throws {
        let publicStore = FakePublicRemindersStore()
        let kept = try publicStore.createList(title: "granny-ci-smoke-keep", account: "iCloud", color: nil)
        _ = try publicStore.createList(title: "granny-ci-smoke-old-run", account: "iCloud", color: nil)
        let privateStore = SplitIdentityPrivateStore()
        privateStore.extraGroups = [
            ReminderGroupRecord(id: "GRP-KEEP", title: "granny-ci-smoke-keep", account: "iCloud"),
            .init(id: "GRP-PARENT", title: "granny-ci-smoke-parent", childListIds: [kept.id]),
            ReminderGroupRecord(id: "GRP-OLD", title: "granny-ci-smoke-grp", account: "iCloud")
        ]
        let service = RemindersWriteService(
            publicStore: publicStore, privateStore: privateStore,
            config: .init(excludeLists: ["granny-ci-smoke-keep"])
        )
        let report = try await service.reapSmokeOrphans()
        #expect(report.listsRemoved == ["granny-ci-smoke-old-run"])
        #expect(report.groupsRemoved == ["granny-ci-smoke-grp"])
        #expect(publicStore.storedLists.map(\.title).contains("granny-ci-smoke-keep"))
        #expect(privateStore.deletedGroupIds == ["GRP-OLD"])
    }

    @Test("The smoke reaper deletes no Reminder List outside a configured allowlist")
    func reaperHonorsAllowlist() async throws {
        let publicStore = FakePublicRemindersStore()
        _ = try publicStore.createList(title: "granny-ci-smoke-old-run", account: "iCloud", color: nil)
        _ = try publicStore.createList(title: "granny-ci-smoke-scoped", account: "iCloud", color: nil)
        let privateStore = SplitIdentityPrivateStore()
        privateStore.extraGroups = [.init(id: "G-2", title: "granny-ci-smoke-other")]
        let service = RemindersWriteService(
            publicStore: publicStore, privateStore: privateStore,
            config: .init(lists: ["Studio Ops", "granny-ci-smoke-scoped"])
        )
        let report = try await service.reapSmokeOrphans()
        #expect(report.listsRemoved == ["granny-ci-smoke-scoped"])
        #expect(report.groupsRemoved.isEmpty && privateStore.deletedGroupIds.isEmpty)
        #expect(publicStore.storedLists.map(\.title).contains("granny-ci-smoke-old-run"))
    }

    @Test("Recently Deleted hides and refuses to restore items whose source list cannot be named under exclusions")
    func deletedItemsWithUnknownSourceListFailClosed() async throws {
        let config = GrannyRemindersConfig(excludeLists: ["Hidden Vault"])
        let reads = RemindersReadService(
            config: config, permissions: { (.granted, .granted) },
            deletedReader: StubDeletedRemindersReader(records: Self.trash)
        )
        #expect(try reads.deleted().results.map(\.title) == ["Visible"])

        let privateStore = SplitIdentityPrivateStore()
        privateStore.trash = Self.trash
        let writes = RemindersWriteService(
            publicStore: FakePublicRemindersStore(), privateStore: privateStore, config: config
        )
        await #expect {
            _ = try await writes.restore(id: Self.unknownOrigin, toList: "Studio Ops")
        } throws: { ($0 as? GrannyError)?.exitCode == .permissionOrGuardBlocked }
        let restored = try await writes.restore(id: "66666666-6666-4666-8666-666666666666", toList: "Studio Ops")
        #expect(restored.exitCode == .success)

        let unscoped = RemindersReadService(
            permissions: { (.granted, .granted) }, deletedReader: StubDeletedRemindersReader(records: Self.trash)
        )
        #expect(try unscoped.deleted().results.count == 3)
    }
}
