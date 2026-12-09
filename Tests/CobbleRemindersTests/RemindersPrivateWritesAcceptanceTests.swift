import SmithTestSupport
import CReminderKit
import Foundation
import SmithCore
import SmithIdentity
import CobbleReminders
import Testing

@Suite("Reminders Private Writes, Uncertain Write, Clone-Delete, and Smart Lists Acceptance")
struct RemindersPrivateWritesAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("Three-stage create returns Uncertain Write (exit 5, retrySafe: false) when Phase 2 fails after Phase 1")
    func phase2FailureReturnsUncertainWriteWithZeroDuplicates() async throws {
        let publicStore = FakePublicRemindersStore()
        let privateStore = FakePrivateRemindersStore()
        privateStore.failMutationError = SmithError(
            code: "reminderkit_save_failed",
            message: "Simulated REMSaveRequest commit failure",
            exitCode: .runtimeOrUncertainFailure
        )
        let service = Self.makeService(publicStore: publicStore, privateStore: privateStore)

        let output = try await service.create(ReminderCreateRequest(
            title: "Compound task", list: "Studio Ops", notes: "Human note only",
            due: "2026-12-04", flagged: true, urls: ["https://example.com/brief"], tags: ["launch"]
        ))

        #expect(publicStore.createdCount == 1)
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        let receipt = output.results.first
        #expect(receipt?.status == "uncertain" && receipt?.retrySafe == false)
        #expect(receipt?.id?.count == 36)
        #expect(receipt?.committedFields.contains("title") == true && receipt?.failedFields?.isEmpty == false)
        #expect(receipt?.nextCommand?.contains("reminders update") == true)

        let json = try #require(String(data: try SmithRenderer.renderList(output).stdout, encoding: .utf8))
        #expect(json.contains("\"retrySafe\":false"))
    }

    @Test("URL validator accepts public web and safe app links without mutating notes, blocking file/js/private IPs")
    func richURLValidationAndCleanNotesInvariant() async throws {
        #expect(try ReminderURLValidator.validate("https://example.com/doc") == "https://example.com/doc")
        #expect(try ReminderURLValidator.validate("obsidian://open?vault=Notes") == "obsidian://open?vault=Notes")
        #expect(try ReminderURLValidator.validate("applenotes://note/123") == "applenotes://note/123")
        let msgLink = "message://%3Cabc@example.com%3E"
        #expect(try ReminderURLValidator.validate(msgLink) == msgLink)

        let blocked = [
            "file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi",
            "http://localhost:8080/admin", "http://127.0.0.1/secret", "http://192.168.1.10/router"
        ]
        for bad in blocked {
            do {
                _ = try ReminderURLValidator.validate(bad)
                Issue.record("Expected blocked URL '\(bad)' to fail validation")
            } catch let error as SmithError {
                #expect(error.exitCode == .usageError)
            }
        }

        let service = Self.makeService(
            publicStore: FakePublicRemindersStore(), privateStore: FakePrivateRemindersStore()
        )
        let created = try await service.create(ReminderCreateRequest(
            title: "Link card task", list: "Studio Ops", notes: "Keep clean",
            urls: ["obsidian://open?vault=Studio"], tags: ["ops"]
        ))
        #expect(created.resolvedExitCode == .success)
        #expect(created.results.first?.reminder?.notes == "Keep clean")
        #expect(created.results.first?.reminder?.richLinks == ["obsidian://open?vault=Studio"])
    }

    @Test("1-level Subtask guard, urgent capability gating, Early Reminder due requirement, and Contact Resolution")
    func subtaskDepthGuardUrgentGatingEarlyReminderAndMessagingContact() async throws {
        let publicStore = FakePublicRemindersStore()
        let privateStore = FakePrivateRemindersStore()
        privateStore.missingUrgentCapability = true
        let contacts = FixtureContactStore(cards: [
            ContactCard(
                id: "C-1", displayName: "Jordan Lee",
                phoneHandles: ["+14155550199"], emailHandles: ["jordan@example.com"]
            )
        ])
        let service = Self.makeService(
            publicStore: publicStore, privateStore: privateStore, resolver: ContactResolver(store: contacts)
        )

        await #expect(throws: SmithError.self) {
            _ = try await service.create(ReminderCreateRequest(
                title: "Grandchild subtask", list: "Studio Ops", parentId: "BBBBBBBB-0000-4000-8000-000000000021"
            ))
        }
        #expect(publicStore.createdCount == 0)

        let nonUrgent = try await service.update(ReminderUpdateRequest(
            targetId: "AAAAAAAA-0000-4000-8000-000000000010", flagged: true, messagingContact: "Jordan Lee"
        ))
        #expect(nonUrgent.resolvedExitCode == .success && privateStore.lastPlan?.messagingPhones == ["+14155550199"])

        do {
            _ = try await service.update(
                ReminderUpdateRequest(targetId: "AAAAAAAA-0000-4000-8000-000000000010", urgent: true)
            )
            Issue.record("Expected --urgent to fail preflight when urgent capability is absent")
        } catch let error as SmithError {
            #expect(error.code == "capability_unavailable")
        }

        await #expect(throws: SmithError.self) {
            _ = try await service.create(
                ReminderCreateRequest(title: "Early without due", list: "Studio Ops", earlyReminder: "1d")
            )
        }
    }

    @Test("Cross-list move guards, automatic unshared subtask clone_delete, and Smart List filter preservation")
    func crossListMoveCloneDeleteAndSmartListFilterPreservation() async throws {
        let publicStore = FakePublicRemindersStore()
        let privateStore = FakePrivateRemindersStore()
        let service = Self.makeService(publicStore: publicStore, privateStore: privateStore)

        do {
            _ = try await service.move(
                ReminderMoveRequest(targetId: "AAAAAAAA-0000-4000-8000-000000000010", toList: "Local Scratch")
            )
            Issue.record("Expected cross_account_move_unsupported")
        } catch let error as SmithError {
            #expect(error.code == "cross_account_move_unsupported")
        }

        await #expect(throws: SmithError.self) {
            _ = try await service.move(ReminderMoveRequest(
                targetId: "AAAAAAAA-0000-4000-8000-000000000010", toList: "Shared Crew", allowCopy: false
            ))
        }

        let cloned = try await service.move(
            ReminderMoveRequest(targetId: "AAAAAAAA-0000-4000-8000-000000000020", toList: "Errands")
        )
        #expect(cloned.resolvedExitCode == .success && cloned.results.first?.moveMethod == "clone_delete")
        #expect(cloned.results.first?.previousId == "AAAAAAAA-0000-4000-8000-000000000020")
        #expect(cloned.results.first?.id == "DDDDDDDD-0000-4000-8000-000000000099")

        publicStore.items["AAAAAAAA-0000-4000-8000-000000000020"] = ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000020", title: "Parent 2",
            listId: "11111111-1111-4111-8111-111111111111", listTitle: "Studio Ops", account: "iCloud",
            subtasks: [ReminderSubtaskSummary(id: "BBBBBBBB-0000-4000-8000-000000000021", title: "Child")],
            openSubtaskCount: 1
        )
        publicStore.failDeleteId = "AAAAAAAA-0000-4000-8000-000000000020"
        let uncertain = try await service.move(
            ReminderMoveRequest(targetId: "AAAAAAAA-0000-4000-8000-000000000020", toList: "Errands")
        )
        #expect(uncertain.resolvedExitCode == .runtimeOrUncertainFailure && uncertain.results.first?.retrySafe == false)
        #expect(uncertain.results.first?.previousId == "AAAAAAAA-0000-4000-8000-000000000020")
        #expect(uncertain.results.first?.id == "DDDDDDDD-0000-4000-8000-000000000099")

        #expect(throws: SmithError.self) {
            _ = try SmartListFilterCodec.encode(ReminderSmartListFilterInput(includeLists: ["A", "B"]))
        }
        #expect(throws: SmithError.self) {
            _ = try SmartListFilterCodec.encode(ReminderSmartListFilterInput(excludeLists: ["Archive"]))
        }
        let renamedSL = try await service.updateSmartList(target: "SL-1", newTitle: "Renamed Radar", filter: nil)
        #expect(renamedSL.resolvedExitCode == .success && privateStore.lastUpdatedSmartListFilterData == nil)
    }

    @Test("Restoring a deleted Reminder into a different account fails with cross_account_restore_unsupported")
    func crossAccountDeletedReminderRestoreFails() async throws {
        let publicStore = FakePublicRemindersStore()
        let privateStore = SplitIdentityPrivateStore()
        let deletedId = "99999999-9999-4999-8999-999999999999"
        privateStore.trash = [
            DeletedReminderRecord(id: deletedId, title: "Archived iCloud Task", listTitle: "Studio Ops",
                                  account: "iCloud")
        ]
        let service = RemindersWriteService(
            publicStore: publicStore, privateStore: privateStore, geocoder: FakeGeocoder(),
            timeZone: Self.utc, now: { Self.fixedNow }
        )
        do {
            _ = try await service.restore(id: deletedId, toList: "Local Scratch", account: "On My Mac")
            Issue.record("Expected cross_account_restore_unsupported")
        } catch let error as SmithError {
            #expect(error.code == "cross_account_restore_unsupported")
            #expect(error.exitCode == .usageError)
        }
    }

    private static func makeService(
        publicStore: FakePublicRemindersStore,
        privateStore: FakePrivateRemindersStore,
        resolver: ContactResolver? = nil
    ) -> RemindersWriteService {
        RemindersWriteService(
            publicStore: publicStore, privateStore: privateStore, geocoder: FakeGeocoder(),
            contactResolver: resolver, timeZone: utc, now: { fixedNow }
        )
    }
}
