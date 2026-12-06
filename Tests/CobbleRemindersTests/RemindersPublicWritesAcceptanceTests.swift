import Foundation
import SmithCore
import CobbleReminders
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
        #expect((lastFri.daysOfWeek ?? []).contains { $0.lowercased().contains("fri") })
        #expect(lastFri.setPositions == [-1] || (lastFri.daysOfWeek ?? []).contains("-1:fri"))

        let biweekly = try RecurrenceBuilder.parse("weekly x2 tue,thu", count: 6, timeZone: Self.utc)
        #expect(biweekly.frequency == "weekly" && biweekly.interval == 2 && biweekly.count == 6)

        let monthDays = try RecurrenceBuilder.parse("monthly 1,15", until: "2027-06-01", timeZone: Self.utc)
        #expect(monthDays.frequency == "monthly" && monthDays.daysOfMonth == [1, 15] && monthDays.endDate != nil)

        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(
            publicStore: store,
            geocoder: FakeGeocoder(),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )

        do {
            _ = try await service.create(ReminderCreateRequest(
                title: "Recurring without due",
                list: "Studio Ops",
                recurrence: "weekly"
            ))
            Issue.record("Expected recurrence without --due to fail in Phase 0")
        } catch let error as SmithError {
            #expect(error.exitCode == .usageError)
            #expect(store.createdCount == 0)
        }
    }

    @Test("Update preserves existing relative and geofence alarms on due-date edits unless --clear-alarms is set")
    func alarmPreservationAndPhase0GeocoderGuards() async throws {
        let store = FakePublicRemindersStore()
        let geocoder = FakeGeocoder()
        let service = RemindersWriteService(
            publicStore: store,
            geocoder: geocoder,
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )

        // Personal label ("Home") and city-only address rejected in Phase 0 before store writes
        for badLocation in [
            ReminderLocationInput(address: "Home"),
            ReminderLocationInput(address: "CityOnlyNoStreet")
        ] {
            do {
                _ = try await service.create(ReminderCreateRequest(
                    title: "Geofenced",
                    list: "Studio Ops",
                    location: badLocation
                ))
                Issue.record("Expected Phase 0 geocoder guard to reject \(badLocation)")
            } catch let error as SmithError {
                #expect(error.exitCode == .usageError)
                #expect(store.createdCount == 0)
            }
        }

        // Rescheduling due date preserves existing relative/geofence alarms and non-public triggers
        let updated = try await service.update(ReminderUpdateRequest(
            targetId: "AAAAAAAA-0000-4000-8000-000000000010",
            due: "2026-12-03 11:00"
        ))
        #expect(updated.resolvedExitCode == .success)
        #expect(store.lastUpdateSpec?.preserveNonPublicTriggers == true)
        #expect(store.lastUpdateSpec?.clearAlarms == false)
    }

    @Test("Target resolution (--title ambiguity), plural complete/delete batches, list-delete --force, and --dry-run")
    func targetResolutionPluralBatchesListForceAndDryRun() async throws {
        let store = FakePublicRemindersStore()
        let service = RemindersWriteService(
            publicStore: store,
            geocoder: FakeGeocoder(),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )

        // Ambiguous --title fails with exit 10 + candidates
        do {
            _ = try await service.update(ReminderUpdateRequest(matchTitle: "Duplicate open title", newTitle: "Renamed"))
            Issue.record("Expected ambiguous_target on 2 open matches")
        } catch let error as SmithError {
            #expect(error.code == "ambiguous_target")
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates?.count == 2)
        }

        // --dry-run makes zero mutations and reports weekday
        let preview = try await service.create(ReminderCreateRequest(
            title: "Previewed item",
            list: "Studio Ops",
            due: "2026-12-02 10:00",
            dryRun: true
        ))
        #expect(preview.outcome.dryRun == true)
        #expect(preview.results.first?.dueWeekday == "Wednesday")
        #expect(store.createdCount == 0)

        // Plural complete with one valid + one missing ID reports per-item outcome and exits 5
        let batch = try await service.setCompleted(
            targets: ["AAAAAAAA-0000-4000-8000-000000000010", "FFFFFFFF-0000-4000-8000-999999999999"],
            completed: true
        )
        #expect(batch.results.count == 2)
        #expect(batch.hasBatchPartialFailure == true)
        #expect(batch.resolvedExitCode == .runtimeOrUncertainFailure)

        // Non-empty list-delete requires --force, while task delete needs no --force
        let taskDelete = try await service.delete(targets: ["AAAAAAAA-0000-4000-8000-000000000010"])
        #expect(taskDelete.resolvedExitCode == .success && taskDelete.results.first?.deleted == true)

        do {
            _ = try await service.deleteList(target: "Studio Ops", force: false)
            Issue.record("Expected non-empty list-delete without --force to fail")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked || error.exitCode == .usageError)
        }
        let forcedListDelete = try await service.deleteList(target: "Studio Ops", force: true)
        #expect(forcedListDelete.resolvedExitCode == .success)
    }
}

final class FakeGeocoder: RemindersGeocoder, @unchecked Sendable {
    func resolveGeofence(_ input: ReminderLocationInput) async throws -> ResolvedGeofence {
        if let lat = input.latitude, let lon = input.longitude {
            return ResolvedGeofence(
                title: input.title ?? "Pinned Location",
                latitude: lat,
                longitude: lon,
                radiusMeters: input.radiusMeters ?? 100,
                proximity: input.proximity ?? "arriving"
            )
        }
        let addr = (input.address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if ["home", "work", "office", "gym"].contains(addr.lowercased()) || addr == "CityOnlyNoStreet" {
            throw SmithError(
                code: "invalid_location",
                message: "Street-confirmed address required.",
                exitCode: .usageError
            )
        }
        return ResolvedGeofence(
            title: input.title ?? addr,
            formattedAddress: "350 5th Ave, New York, NY",
            latitude: 40.7484,
            longitude: -73.9857
        )
    }
}

final class FakePublicRemindersStore: RemindersPublicStore, @unchecked Sendable {
    var status: RemindersAccessStatus = .granted
    var createdCount = 0
    var lastUpdateSpec: PublicReminderUpdateSpec?
    var storedLists: [ReminderListRecord] = [
        ReminderListRecord(
            id: "11111111-1111-4111-8111-111111111111",
            title: "Studio Ops",
            account: "iCloud",
            accountId: "ACC-1",
            openCount: 3
        ),
        ReminderListRecord(
            id: "22222222-2222-4222-8222-222222222222",
            title: "Errands",
            account: "iCloud",
            accountId: "ACC-1",
            openCount: 0
        ),
        ReminderListRecord(
            id: "33333333-3333-4333-8333-333333333333",
            title: "Local Scratch",
            account: "On My Mac",
            accountId: "ACC-LOCAL",
            openCount: 0
        ),
        ReminderListRecord(
            id: "44444444-4444-4444-8444-444444444444",
            title: "Shared Crew",
            account: "iCloud",
            accountId: "ACC-1",
            shared: true,
            openCount: 1
        )
    ]
    var items: [String: ReminderRecord] = [
        "AAAAAAAA-0000-4000-8000-000000000010": ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000010",
            title: "Existing scheduled item",
            listId: "11111111-1111-4111-8111-111111111111",
            listTitle: "Studio Ops",
            account: "iCloud",
            dueDate: "2026-12-01T16:00:00Z",
            alarms: [ReminderAlarmRecord(kind: "relative", relativeOffsetSeconds: -900)]
        ),
        "AAAAAAAA-0000-4000-8000-000000000011": ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000011",
            title: "Duplicate open title",
            listId: "11111111-1111-4111-8111-111111111111",
            listTitle: "Studio Ops",
            account: "iCloud"
        ),
        "AAAAAAAA-0000-4000-8000-000000000012": ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000012",
            title: "Duplicate open title",
            listId: "22222222-2222-4222-8222-222222222222",
            listTitle: "Errands",
            account: "iCloud"
        ),
        "AAAAAAAA-0000-4000-8000-000000000020": ReminderRecord(
            id: "AAAAAAAA-0000-4000-8000-000000000020",
            title: "Parent with subtask",
            listId: "11111111-1111-4111-8111-111111111111",
            listTitle: "Studio Ops",
            account: "iCloud",
            subtasks: [ReminderSubtaskSummary(id: "BBBBBBBB-0000-4000-8000-000000000021", title: "Child step")],
            openSubtaskCount: 1
        ),
        "BBBBBBBB-0000-4000-8000-000000000021": ReminderRecord(
            id: "BBBBBBBB-0000-4000-8000-000000000021",
            title: "Child step",
            listId: "11111111-1111-4111-8111-111111111111",
            listTitle: "Studio Ops",
            account: "iCloud",
            parentId: "AAAAAAAA-0000-4000-8000-000000000020"
        )
    ]
    var failDeleteId: String?

    func authorizationStatus() -> RemindersAccessStatus { status }
    func lists() throws -> [ReminderListRecord] { storedLists }
    func reminders(includeCompleted: Bool) throws -> [ReminderRecord] {
        items.values.filter { includeCompleted || $0.completed != true }.sorted { $0.id < $1.id }
    }
    func createReminder(_ draft: PublicReminderWriteSpec) throws -> ReminderRecord {
        createdCount += 1
        let newId = String(format: "CCCCCCCC-0000-4000-8000-%012d", createdCount)
        let listTitle = storedLists.first { $0.id == draft.listId }?.title ?? "Studio Ops"
        let record = ReminderRecord(
            id: newId, title: draft.title, listId: draft.listId, listTitle: listTitle, account: "iCloud",
            dueDate: draft.due?.formatted, startDate: draft.start?.formatted, allDay: draft.due?.isAllDay ?? false,
            priority: draft.priority, notes: draft.notes, url: draft.schemeCompatibleURL,
            alarms: draft.alarms, recurrence: draft.recurrence
        )
        items[newId] = record
        return record
    }
    func updateReminder(id: String, _ mutation: PublicReminderUpdateSpec) throws -> ReminderRecord {
        lastUpdateSpec = mutation
        guard let existing = items[id] else {
            throw SmithError(code: "reminder_not_found", message: "Not found", exitCode: .notFound)
        }
        let updated = ReminderRecord(
            id: existing.id, title: mutation.title ?? existing.title, listId: existing.listId,
            listTitle: existing.listTitle, account: existing.account, parentId: existing.parentId,
            dueDate: mutation.clearDue ? nil : (mutation.due?.formatted ?? existing.dueDate),
            notes: mutation.clearNotes ? nil : (mutation.notes ?? existing.notes),
            subtasks: existing.subtasks ?? [], openSubtaskCount: existing.openSubtaskCount ?? 0,
            alarms: existing.alarms ?? []
        )
        items[id] = updated
        return updated
    }
    func setCompleted(id: String, completed: Bool) throws -> ReminderRecord {
        guard let existing = items[id] else {
            throw SmithError(code: "reminder_not_found", message: "Not found", exitCode: .notFound)
        }
        let updated = ReminderRecord(
            id: existing.id, title: existing.title, listId: existing.listId, listTitle: existing.listTitle,
            completed: completed
        )
        items[id] = updated
        return updated
    }
    func deleteReminder(id: String) throws {
        if failDeleteId == id {
            throw SmithError(code: "delete_failed", message: "Injected source delete failure",
                              exitCode: .runtimeOrUncertainFailure)
        }
        guard items.removeValue(forKey: id) != nil else {
            throw SmithError(code: "reminder_not_found", message: "Not found", exitCode: .notFound)
        }
    }
    func moveReminderInPlace(id: String, toListId: String) throws -> ReminderRecord {
        guard let existing = items[id], let target = storedLists.first(where: { $0.id == toListId }) else {
            throw SmithError(code: "reminder_not_found", message: "Not found", exitCode: .notFound)
        }
        let moved = ReminderRecord(id: existing.id, title: existing.title, listId: target.id, listTitle: target.title)
        items[id] = moved
        return moved
    }
    func createList(title: String, account: String?, color: String?) throws -> ReminderListRecord {
        let rec = ReminderListRecord(
            id: UUID().uuidString.uppercased(), title: title, account: account ?? "iCloud", color: color
        )
        storedLists.append(rec)
        return rec
    }
    func updateList(id: String, title: String?, color: String?) throws -> ReminderListRecord {
        ReminderListRecord(id: id, title: title ?? "Studio Ops", account: "iCloud", color: color)
    }
    func deleteList(id: String) throws {
        storedLists.removeAll { $0.id == id }
    }
}
