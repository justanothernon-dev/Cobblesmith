import CReminderKit
import Foundation
import GrannyCore
@testable import GrannyReminders
import Testing

@Suite("Reminders split-identifier targets, parents, ordering anchors, and in-place moves")
struct RemindersSplitIdentityEdgeTests {
    private static let scheduled = "AAAAAAAA-0000-4000-8000-000000000010"
    private static let duplicate = "AAAAAAAA-0000-4000-8000-000000000011"
    private static let parent = "AAAAAAAA-0000-4000-8000-000000000020"
    private static let child = "BBBBBBBB-0000-4000-8000-000000000021"
    private static let scheduledNative = "EEEEEEEE-0000-4000-8000-000000000010"
    private static let duplicateNative = "FFFFFFFF-0000-4000-8000-000000000011"
    private static let errands = "22222222-2222-4222-8222-222222222222"

    private struct Fixture {
        let publicStore = FakePublicRemindersStore()
        let privateStore = SplitIdentityPrivateStore()
        var service: RemindersWriteService { .init(publicStore: publicStore, privateStore: privateStore) }

        init() {
            privateStore.nativeByAlias = [scheduled: scheduledNative, duplicate: duplicateNative]
        }
    }

    @Test("A unique native hex prefix resolves through its alias for update and plural targets")
    func nativePrefixResolvesAcrossAliases() async throws {
        let fixture = Fixture()
        let publicStore = fixture.publicStore
        let service = fixture.service
        let updated = try await service.update(.init(targetId: "eeeeeeee-0000", newTitle: "Via native prefix"))
        #expect(updated.exitCode == .success)
        #expect(updated.results.first?.id == Self.scheduledNative)
        #expect(publicStore.items[Self.scheduled]?.title == "Via native prefix")

        let completed = try await service.setCompleted(targets: ["EEEEEEEE", Self.scheduled], completed: true)
        #expect(completed.exitCode == .success && completed.results.count == 1)
        #expect(completed.results.first?.id == Self.scheduledNative)
        #expect(publicStore.items[Self.scheduled]?.completed == true)
    }

    @Test func sharedPublicAliasKeepsBothListsAndDispatchTargets() async throws {
        let base = FakePublicRemindersStore()
        let ops = try #require(base.storedLists.first { $0.title == "Studio Ops" })
        let shared = Self.scheduled
        let one = ReminderRecord(id: shared, title: "First", listId: ops.id, listTitle: ops.title)
        let two = ReminderRecord(id: shared, title: "Second", listId: Self.errands, listTitle: "Errands")
        let publicStore = UnverifiedUpdatePublicStore(
            base: base, records: [one, two], writeIdsByList: [ops.id: Self.scheduled, Self.errands: Self.duplicate]
        )
        let privateStore = SplitIdentityPrivateStore()
        privateStore.nativesByList = [
            ops.id: [shared: Self.scheduledNative], Self.errands: [shared: Self.duplicateNative]
        ]
        let service = RemindersWriteService(publicStore: publicStore, privateStore: privateStore)
        await #expect {
            _ = try await service.update(.init(targetId: Self.scheduledNative, list: "Errands", newTitle: "Wrong list"))
        } throws: { ($0 as? GrannyError)?.code == "not_found" }
        let result = try await service.setCompleted(targets: ["EEEEEEEE", "FFFFFFFF"], completed: true)
        #expect(result.results.map(\.status) == ["verified", "verified"])
        #expect(base.items[Self.scheduled]?.completed == true && base.items[Self.duplicate]?.completed == true)
    }

    @Test("A prefix matching one alias and another record's native identifier is ambiguous")
    func mixedNamespacePrefixIsAmbiguous() async throws {
        let fixture = Fixture()
        let publicStore = fixture.publicStore
        let privateStore = fixture.privateStore
        let service = fixture.service
        privateStore.nativeByAlias[Self.parent] = Self.child
        await #expect {
            _ = try await service.delete(targets: [Self.child])
        } throws: { ($0 as? GrannyError)?.code == "ambiguous_target" }
        await #expect {
            _ = try await service.update(.init(targetId: "BBBBBBBB", newTitle: "Wrong record"))
        } throws: { error in
            let failure = error as? GrannyError
            return failure?.code == "ambiguous_target" && failure?.exitCode == .ambiguousTarget
                && failure?.candidates?.count == 2
        }
        #expect(publicStore.items[Self.child]?.title == "Child step")

        let batch = try await service.setCompleted(targets: ["BBBBBBBB", Self.duplicate], completed: true)
        #expect(batch.results.map(\.status) == ["failed", "verified"])
        #expect(batch.results.first?.error?.code == "ambiguous_target")
        #expect(publicStore.items[Self.child]?.completed == false)
    }

    @Test("Parent and ordering anchors given as native prefixes reach the private plan as native identifiers")
    func parentAndAnchorsUseNativeIdentifiers() async throws {
        let fixture = Fixture()
        let privateStore = fixture.privateStore
        let service = fixture.service
        let subtask = try await service.create(.init(title: "Nested step", parentId: "EEEEEEEE"))
        #expect(subtask.exitCode == .success)
        #expect(privateStore.lastPlan?.parentId == Self.scheduledNative)

        let placed = try await service.create(.init(
            title: "Placed step", list: "Studio Ops", placement: .init(beforeId: "EEEEEEEE")
        ))
        #expect(placed.exitCode == .success)
        #expect(privateStore.lastPlan?.placement?.beforeId == Self.scheduledNative)

        let reordered = try await service.reorder(.init(
            targetId: Self.duplicate, placement: .init(afterId: Self.scheduled)
        ))
        #expect(reordered.exitCode == .success)
        #expect(privateStore.lastReorderPlacement?.afterId == Self.scheduledNative)

        await #expect {
            _ = try await service.reorder(.init(targetId: Self.scheduled, placement: .init(beforeId: "EEEEEEEE")))
        } throws: { ($0 as? GrannyError)?.code == "invalid_placement" }
    }

    @Test("An in-place move without a Section returns the native identifier after native destination readback")
    func inPlaceMoveReturnsNativeIdentifier() async throws {
        let fixture = Fixture()
        let privateStore = fixture.privateStore
        let service = fixture.service
        let moved = try await service.move(.init(targetId: Self.duplicate, toList: "Errands"))
        let receipt = try #require(moved.results.first)
        #expect(moved.exitCode == .success && receipt.moveMethod == "in_place")
        #expect(receipt.id == Self.duplicateNative && receipt.reminder?.id == Self.duplicateNative)
        #expect(receipt.listId == Self.errands)

        let failing = Fixture()
        let failingStore = failing.privateStore
        let failingService = failing.service
        failingStore.detailsHook = { item, _ in
            guard item.listId == Self.errands else { return nil }
            throw GrannyError(code: "precondition_failed", message: "Reminder is in another list.")
        }
        let unverified = try await failingService.move(.init(targetId: Self.duplicate, toList: "Errands"))
        let uncertain = try #require(unverified.results.first)
        #expect(unverified.exitCode == .runtimeOrUncertainFailure && uncertain.status == "uncertain")
        #expect(uncertain.id == Self.duplicateNative && uncertain.retrySafe == false)
        #expect(uncertain.committedFields == ["move"] && uncertain.failedFields == ["readback"])
        #expect(privateStore.detailsCalls > 0)
    }

    @Test func moveCanChangeItsPublicAliasWhileKeepingItsNativeIdentity() async throws {
        let fixture = Fixture()
        let alias = "DDDDDDDD-0000-4000-8000-000000000012"
        let publicStore = UnverifiedUpdatePublicStore(base: fixture.publicStore, movedAlias: alias)
        fixture.privateStore.detailsHook = { record, _ in
            guard record.id == alias else { return nil }
            return .init(id: alias, title: "Alias collision", listId: record.listId, listTitle: record.listTitle)
        }
        let service = RemindersWriteService(publicStore: publicStore, privateStore: fixture.privateStore)
        let output = try await service.move(.init(targetId: Self.duplicate, toList: "Errands"))
        #expect(output.results.first?.status == "verified" && output.results.first?.id == Self.duplicateNative)
    }

    @Test func uncertainDeleteReportsCanonicalInspectionTargetAndField() async throws {
        let fixture = Fixture()
        let publicStore = UnverifiedUpdatePublicStore(base: fixture.publicStore, uncertainDelete: true)
        let service = RemindersWriteService(publicStore: publicStore, privateStore: fixture.privateStore)
        fixture.privateStore.failIdentityReadback = true
        let output = try await service.delete(targets: [Self.duplicateNative])
        let receipt = try #require(output.results.first)
        #expect(receipt.status == "uncertain" && receipt.retrySafe == false)
        #expect(receipt.id == Self.duplicateNative && receipt.failedFields == ["deleted"])
        #expect(receipt.nextCommand == "granny reminders get \(Self.duplicateNative)")
    }

    @Test func failedIdentityLookupAfterCreateStopsBeforePrivateMutation() async throws {
        let fixture = Fixture()
        fixture.privateStore.failIdentityReadback = true
        let output = try await fixture.service.create(.init(title: "Fixture", list: "Errands", flagged: true))
        let receipt = try #require(output.results.first)
        #expect(receipt.status == "uncertain" && receipt.failedFields.contains("flagged"))
        #expect(receipt.id == nil && receipt.nextCommand == "granny reminders lists")
        #expect(fixture.publicStore.createdCount == 1 && fixture.privateStore.lastPlan == nil)
    }

    @Test func uncertainPublicCreateResolvesOnlyAProvenRecoveryIdentity() async throws {
        let privateStore = SplitIdentityPrivateStore()
        let firstAlias = "CCCCCCCC-0000-4000-8000-000000000001"
        privateStore.nativesByList[Self.errands] = [firstAlias: Self.scheduledNative]
        let store = UnverifiedUpdatePublicStore(base: FakePublicRemindersStore(), uncertainCreate: true)
        let writes = RemindersWriteService(publicStore: store, privateStore: privateStore)
        let first = try await writes.create(.init(title: "First", list: "Errands"))
        #expect(first.results.first?.id == Self.scheduledNative)
        privateStore.failIdentityReadback = true
        let second = try await writes.create(.init(title: "Second", list: "Errands"))
        let receipt = try #require(second.results.first)
        #expect(receipt.status == "uncertain" && receipt.id == nil)
        #expect(receipt.nextCommand == "granny reminders lists")
    }

    @Test func moveRefusesSubstitutedNativeSourceBeforeDispatch() async throws {
        let fixture = Fixture()
        fixture.privateStore.detailsHook = { item, _ in
            .init(id: Self.scheduledNative, title: item.title, listId: item.listId, listTitle: item.listTitle)
        }
        await #expect {
            _ = try await fixture.service.move(.init(targetId: Self.duplicateNative, toList: "Errands"))
        } throws: { ($0 as? GrannyError)?.code == "verification_mismatch" }
        #expect(fixture.publicStore.items[Self.duplicate]?.listId != Self.errands)
    }

    @Test("A Section assignment preflights the Section selectors it calls in Phase 2")
    func sectionAssignmentPreflightsSectionSelectors() async throws {
        let plan = PrivateReminderMutationPlan(reminderId: "", listId: "", sectionId: "SEC-1")
        #expect(plan.capabilities.contains([.sections, .sectionMembership]))
        let cleared = PrivateReminderMutationPlan(reminderId: "", listId: "", clearSection: true)
        #expect(cleared.capabilities.contains([.sections, .sectionMembership]))

        let fixture = Fixture()
        let privateStore = fixture.privateStore
        let service = fixture.service
        _ = try await service.move(.init(
            targetId: Self.duplicate, toList: "Errands", toSection: "Morning", dryRun: true
        ))
        #expect(privateStore.preflights.contains { $0.contains([.sections, .sectionMembership]) })
    }
}
