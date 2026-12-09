import CReminderKit
import Foundation
import SmithCore
@testable import CobbleReminders
import Testing

@Suite("Reminders Public Writes, Dates, Recurrence, and Geocoder Acceptance")
struct RemindersPublicWritesAcceptanceTests {
    // Tuesday 2026-12-01 14:20:00Z
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("Deterministic date parser distinguishes all-day vs timed inputs and rejects ambiguous prose")
    func deterministicDateParsingAndProseRejection() throws {
        let allDayInputs = ["2026-12-05", "today", "tomorrow", "+3d", "+2w"]
        for raw in allDayInputs {
            let parsed = try RemindersDateParser.parse(raw, now: Self.fixedNow, timeZone: Self.utc)
            #expect(parsed.isAllDay == true, "Expected all-day for \(raw)")
            #expect(parsed.components.year != nil && parsed.components.month != nil && parsed.components.day != nil)
            #expect(parsed.components.hour == nil && parsed.components.minute == nil)
        }

        let timedInputs = [
            "2026-12-05T09:30:00Z",
            "2026-12-05 09:30",
            "2026-12-05T09:30",
            "today 16:00",
            "tomorrow 08:15",
            "+45m",
            "+2h"
        ]
        for raw in timedInputs {
            let parsed = try RemindersDateParser.parse(raw, now: Self.fixedNow, timeZone: Self.utc)
            #expect(parsed.isAllDay == false, "Expected timed for \(raw)")
            #expect(parsed.components.hour != nil && parsed.components.minute != nil)
        }

        for prose in ["next Friday", "when I get home", "in two weeks maybe", "tomorrow morning"] {
            do {
                _ = try RemindersDateParser.parse(prose, now: Self.fixedNow, timeZone: Self.utc)
                Issue.record("Expected prose date '\(prose)' to fail with exit 2")
            } catch let error as SmithError {
                #expect(error.exitCode == .usageError)
            }
        }
    }

    @Test("Ordinal recurrence builder parses weekday positions and month days; create rejects repeat without due")
    func ordinalRecurrenceAndDueDateRequirement() async throws {
        let lastFri = try RecurrenceBuilder.parse("monthly last-fri", timeZone: Self.utc)
        #expect(lastFri.frequency == "monthly")
        #expect(lastFri.daysOfWeek == ["-1FR"])

        let biweekly = try RecurrenceBuilder.parse("weekly x2 tue,thu", count: 6, timeZone: Self.utc)
        #expect(biweekly.frequency == "weekly" && biweekly.interval == 2 && biweekly.count == 6)

        let monthDays = try RecurrenceBuilder.parse("monthly 1,15", until: "2027-06-01", timeZone: Self.utc)
        #expect(monthDays.frequency == "monthly" && monthDays.daysOfMonth == [1, 15] && monthDays.endDate != nil)

        let store = FakeRemindersStore()
        let service = writeService(store)

        do {
            _ = try await service.create(ReminderCreateRequest(
                title: "Recurring without due",
                list: "Studio Ops",
                recurrence: "weekly"
            ))
            Issue.record("Expected recurrence without --due to fail in Phase 0")
        } catch let error as SmithError {
            #expect(error.exitCode == .usageError)
            #expect(store.mutations.isEmpty)
        }
    }

    @Test func createDestinationPrecedence() async throws {
        let store = FakeRemindersStore()
        let config = CobbleRemindersConfig(defaultList: .init(title: "Studio Ops", account: "ICLOUD"))
        let configured = writeService(store, config: config)
        let standard = writeService(store)
        let parent = FakeRemindersStore.parent
        store.items[parent] = .init(
            id: parent, title: "Parent task", listId: FakeRemindersStore.errands, listTitle: "Errands",
            account: "iCloud"
        )

        // A parent in a different list proves selection order even though the hierarchy guard rejects the write.
        await reminderError("reminder_not_found", .notFound) {
            _ = try await configured.create(.init(title: "Child", parentId: parent))
        }
        _ = try await configured.create(.init(title: "Child", list: "Errands", account: "icloud", parentId: parent))
        _ = try await configured.create(.init(title: "Configured"))
        _ = try await standard.create(.init(title: "Child", parentId: parent))
        _ = try await standard.create(.init(title: "System default"))
        #expect(store.mutations.map(\.listId) == [
            FakeRemindersStore.errands, FakeRemindersStore.studio, FakeRemindersStore.errands, FakeRemindersStore.studio
        ])
        #expect(store.operations.filter { $0 == "default-list" }.count == 1)
    }

    @Test func uuidAndListScopeHydrateOnlyTheRequestedChild() async throws {
        let store = FakeRemindersStore()
        let native = makeNativeReminder()
        native.setValue(FakeRemindersStore.child.lowercased(), forKey: "uuid")
        native.setValue("Child step", forKey: "title")
        native.setValue(FakeRemindersStore.parent, forKey: "parentReminderUUID")
        store.readback = native.record(listTitle: "Studio Ops", account: "iCloud", parentTitle: "Parent task")
        let output = try await writeService(store).update(.init(
            targetId: FakeRemindersStore.child.lowercased(), newTitle: "Child step",
            list: FakeRemindersStore.studio, account: "ICLOUD"
        ))
        let record = try #require(output.results.first?.reminder)
        #expect(record.id == FakeRemindersStore.child)
        #expect(record.listTitle == "Studio Ops" && record.account == "iCloud" && record.parentTitle == "Parent task")
        #expect(store.operations == [
            "list:\(FakeRemindersStore.studio)", "reminder:\(FakeRemindersStore.child):\(FakeRemindersStore.studio)"
        ])
        #expect(store.mutations.count == 1)
    }

    @Test func prefixIncludesCompletedCandidatesBeforeAnyHydration() async throws {
        let store = FakeRemindersStore()
        await #expect {
            _ = try await writeService(store).update(.init(targetId: "aaaaaaaa", newTitle: "Wrong target"))
        } throws: { error in
            guard let error = error as? SmithError else { return false }
            return error.code == "ambiguous_target" && error.exitCode == .ambiguousTarget
                && Set(error.candidates?.map(\.id) ?? []) == [FakeRemindersStore.task, FakeRemindersStore.twin]
        }
        #expect(store.operations == ["lists"] + store.storedLists.map { "candidates:\($0.id):true" })
        #expect(store.mutations.isEmpty)

        store.operations = []
        _ = try await writeService(store).update(.init(
            targetId: "aaaaaaaa", newTitle: "Scoped match", list: FakeRemindersStore.studio
        ))
        #expect(store.operations == [
            "list:\(FakeRemindersStore.studio)", "candidates:\(FakeRemindersStore.studio):true",
            "reminder:\(FakeRemindersStore.task):\(FakeRemindersStore.studio)"
        ])
        #expect(store.mutations.map(\.reminderId) == [FakeRemindersStore.task])
    }

    @Test func listCRUDUsesOneOperationAndCountBackedForce() async throws {
        let store = FakeRemindersStore()
        let service = writeService(store)
        let created = try await service.createList(title: "New list", account: "ICLOUD")
        #expect(created.results.first?.id == FakeRemindersStore.created)
        let updated = try await service.updateList(
            target: FakeRemindersStore.created, account: "icloud", newTitle: "Renamed", group: "Work",
            appearance: .init(color: "#123456", emoji: "🧭")
        )
        let receipt = try #require(updated.results.first)
        #expect(receipt.title == "Renamed")
        #expect(receipt.changes?.contains(.init(field: "color", after: "#123456")) == true)
        #expect(receipt.changes?.contains(.init(field: "emblem", after: "🧭")) == true)
        #expect(receipt.changes?.contains(.init(field: "group", after: "GRP-1")) == true)
        let emblem = try await service.updateList(
            target: FakeRemindersStore.created, appearance: .init(emblem: "bookmarks1")
        )
        #expect(emblem.results.first?.changes?.contains(.init(field: "emblem", after: "bookmarks1")) == true)
        for pinned in [true, false] {
            _ = try await service.setListPinned(target: FakeRemindersStore.created, pinned: pinned)
        }

        let id = FakeRemindersStore.created
        store.counts[id] = 1
        await reminderError("list_not_empty", .permissionOrGuardBlocked) {
            _ = try await service.deleteList(target: id)
        }
        #expect(!store.operations.contains("delete-list:\(id)"))
        let deleted = try await service.deleteList(target: id, force: true)
        #expect(deleted.results.first?.deleted == true)
        #expect(store.operations.filter { !$0.hasPrefix("list:") && $0 != "lists" } == [
            "create-list", "update-list:\(id)", "update-list:\(id)", "pin-list:\(id):true", "pin-list:\(id):false",
            "count:\(id)", "count:\(id)", "delete-list:\(id)"
        ])
    }

    @Test func deleteUsesTheCanonicalIDAndOwningList() async throws {
        let store = FakeRemindersStore()
        let id = FakeRemindersStore.task
        let output = try await writeService(store).delete(targets: [id.lowercased()])
        #expect(output.results.first?.id == id && output.results.first?.deleted == true)
        #expect(store.operations == ["reminder:\(id):-", "delete:\(id):\(FakeRemindersStore.studio)"])
        #expect(store.items[id] == nil && store.mutations.isEmpty)
    }
}
