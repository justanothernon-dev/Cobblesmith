import EventKit
import Foundation
import SmithCore
@testable import CobbleReminders
import Testing

@Suite("Reminders public write helpers")
struct RemindersPublicWritesUnitTests {
    // Tuesday 2026-12-01 14:20:00Z
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:20:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current
    private static let target = "AAAAAAAA-0000-4000-8000-000000000010"
    private static let undated = "AAAAAAAA-0000-4000-8000-000000000011"

    private static func parse(_ raw: String) throws -> ParsedReminderDate {
        try RemindersDateParser.parse(raw, now: fixedNow, timeZone: utc)
    }

    private static func service(_ store: FakePublicRemindersStore) -> RemindersWriteService {
        RemindersWriteService(publicStore: store, geocoder: FakeGeocoder(), timeZone: utc, now: { fixedNow })
    }

    @Test("All-day values carry only calendar and date fields, an ISO date, and an English weekday")
    func allDayShape() throws {
        let parsed = try Self.parse("+2w")
        #expect(parsed.formatted == "2026-12-15" && parsed.weekday == "Tuesday")
        #expect(parsed.components.calendar?.identifier == .gregorian && parsed.components.timeZone == nil)
        #expect(try Self.parse("tomorrow").formatted == "2026-12-02")
    }

    @Test("Timed values carry calendar, zone, date and time and format as ISO-8601 timestamps")
    func timedShape() throws {
        let iso = try Self.parse("2026-12-05T09:30:00Z")
        #expect(iso.formatted == "2026-12-05T09:30:00Z" && iso.weekday == "Saturday")
        #expect(iso.components.timeZone == Self.utc && iso.components.hour == 9 && iso.components.minute == 30)
        #expect(try Self.parse("+45m").formatted == "2026-12-01T15:05:00Z")
        #expect(try Self.parse("today 16:00").formatted == "2026-12-01T16:00:00Z")
    }

    @Test("Impossible or vague dates fail as invalid_date with exact examples")
    func invalidDates() {
        for raw in ["2026-02-30", "2026-12-05 25:00", "+0d", "next week", "+3y"] {
            #expect {
                _ = try Self.parse(raw)
            } throws: { error in
                let error = error as? SmithError
                return error?.code == "invalid_date" && error?.exitCode == .usageError
                    && error?.hint?.contains("tomorrow 09:00") == true
            }
        }
    }

    @Test("Ordinal, interval, and end options parse; misplaced positions and month days fail")
    func recurrenceGrammar() throws {
        let yearly = try RecurrenceBuilder.parse("yearly 2nd-mon", timeZone: Self.utc)
        #expect(yearly.daysOfWeek == ["2MO"])
        let everyThird = try RecurrenceBuilder.parse("daily every 3", until: "2027-01-31", timeZone: Self.utc)
        #expect(everyThird.interval == 3 && everyThird.endDate == "2027-01-31")
        for bad in ["weekly last-fri", "weekly 1,15", "hourly", "monthly 32", "weekly x0"] {
            #expect(throws: SmithError.self) { _ = try RecurrenceBuilder.parse(bad, timeZone: Self.utc) }
        }
        #expect(throws: SmithError.self) {
            _ = try RecurrenceBuilder.parse("daily", until: "2027-01-31", count: 3, timeZone: Self.utc)
        }
    }

    @Test("Ordinal weekdays become EventKit week numbers and survive the round trip")
    func eventKitRecurrence() throws {
        let record = try RecurrenceBuilder.parse("monthly last-fri", count: 4, timeZone: Self.utc)
        let rule = try #require(EventKitReminderMapping.recurrenceRule(from: record))
        #expect(rule.daysOfTheWeek?.first?.dayOfTheWeek == .friday && rule.daysOfTheWeek?.first?.weekNumber == -1)
        #expect(EventKitReminderMapping.recurrenceRecord(rule) == record)
    }

    @Test("Replacing date alarms keeps relative and location alarms; clearing removes all")
    func alarmMutation() {
        let iso = ISO8601DateFormatter()
        let reminder = EKReminder(eventStore: EKEventStore())
        reminder.addAlarm(EKAlarm(relativeOffset: -900))
        reminder.addAlarm(EKAlarm(absoluteDate: Self.fixedNow))
        let place = ReminderAlarmRecord(kind: "location", locationTitle: "Studio", latitude: 40.7, longitude: -74)
        if let geofence = EventKitReminderMapping.alarm(from: place) { reminder.addAlarm(geofence) }
        let newDate = ReminderAlarmRecord(kind: "absolute", absoluteDate: "2026-12-03T10:00:00Z")
        ReminderAlarmMutation.apply(PublicReminderUpdateSpec(replaceDateAlarms: [newDate]), to: reminder)
        let kinds = (reminder.alarms ?? []).map(EventKitReminderMapping.alarmRecord)
        #expect(kinds.filter { $0.kind == "relative" }.count == 1 && kinds.filter { $0.kind == "location" }.count == 1)
        let dates = kinds.filter { $0.kind == "absolute" }.compactMap { $0.absoluteDate.flatMap(iso.date(from:)) }
        #expect(dates == [iso.date(from: "2026-12-03T10:00:00Z")].compactMap { $0 })
        ReminderAlarmMutation.apply(PublicReminderUpdateSpec(clearAlarms: true), to: reminder)
        #expect((reminder.alarms ?? []).isEmpty)
    }

    @Test("Writes fail before any store write when Reminders access is not granted")
    func permissionGate() async {
        let store = FakePublicRemindersStore()
        store.status = .denied
        await #expect {
            _ = try await Self.service(store).delete(targets: [Self.target])
        } throws: { ($0 as? SmithError)?.code == "reminders_permission_required" }
        #expect(store.items[Self.target] != nil)
    }

    @Test("Repeat on an undated Reminder, or with --clear-due, needs a due date")
    func updateRepeatNeedsDue() async {
        let store = FakePublicRemindersStore()
        let requests = [
            ReminderUpdateRequest(targetId: Self.undated, recurrence: "weekly"),
            ReminderUpdateRequest(targetId: Self.target, clearDue: true, recurrence: "weekly")
        ]
        for request in requests {
            await #expect {
                _ = try await Self.service(store).update(request)
            } throws: { ($0 as? SmithError)?.code == "due_date_required_for_repeat" }
        }
        #expect(store.lastUpdateSpec == nil)
    }

    @Test("Personal labels are refused before the geocoder runs")
    func personalLabelBeforeGeocoder() async {
        let store = FakePublicRemindersStore()
        await #expect {
            _ = try await Self.service(store).create(ReminderCreateRequest(
                title: "Pick up", list: "Studio Ops", location: ReminderLocationInput(address: "School")
            ))
        } throws: { ($0 as? SmithError)?.code == "invalid_location" }
        #expect(store.createdCount == 0)
    }

    @Test("--clear-alarms stops trigger preservation; dry-run deletes and list deletes write nothing")
    func clearAlarmsAndDryRuns() async throws {
        let store = FakePublicRemindersStore()
        let service = Self.service(store)
        _ = try await service.update(ReminderUpdateRequest(targetId: Self.target, clearAlarms: true))
        #expect(store.lastUpdateSpec?.preserveNonPublicTriggers == false && store.lastUpdateSpec?.clearAlarms == true)

        let preview = try await service.delete(targets: [Self.target], dryRun: true)
        #expect(preview.outcome.dryRun == true && preview.results.first?.dryRun == true)
        #expect(store.items[Self.target] != nil)
        let listPreview = try await service.deleteList(target: "Studio Ops", force: true, dryRun: true)
        #expect(listPreview.outcome.dryRun == true && store.storedLists.count == 4)
    }

    @Test("Private-only fields are refused before any public write")
    func privateFieldsRefused() async {
        let store = FakePublicRemindersStore()
        await #expect {
            let service = RemindersWriteService(publicStore: store, privateStore: nil)
            _ = try await service.create(ReminderCreateRequest(title: "Tagged", tags: ["ops"]))
        } throws: { ($0 as? SmithError)?.code == "private_write_unavailable" }
        #expect(store.createdCount == 0)
    }

    @Test("uncomplete --title resolves completed Reminders rather than open ones")
    func uncompleteTitleResolvesCompletedReminder() async throws {
        let store = FakePublicRemindersStore()
        let title = try #require(store.items[Self.target]?.title)
        _ = try await Self.service(store).setCompleted(targets: [Self.target], completed: true)
        let reopened = try await Self.service(store).setCompleted(
            targets: [], matchTitle: title, list: "Studio Ops", completed: false
        )
        #expect(reopened.results.first?.id == Self.target && reopened.results.first?.reminder?.completed == nil)
    }

    @Test("Completed-only list-delete requires --force, and --clear-due rejects active repeat rules")
    func completedOnlyListGuardAndExistingRepeatClearDue() async throws {
        let store = FakePublicRemindersStore()
        store.storedLists = [
            ReminderListRecord(
                id: "99999999-9999-4999-8999-999999999999",
                title: "Done Archive",
                account: "iCloud",
                openCount: 0,
                completedCount: 2
            )
        ]
        await #expect {
            _ = try await Self.service(store).deleteList(target: "Done Archive", force: false)
        } throws: { ($0 as? SmithError)?.code == "list_not_empty" }
        #expect(store.storedLists.count == 1)

        store.items[Self.target] = ReminderRecord(
            id: Self.target,
            title: "Weekly standup",
            listId: "99999999-9999-4999-8999-999999999999",
            listTitle: "Done Archive",
            account: "iCloud",
            dueDate: "2026-12-05",
            recurrence: ReminderRecurrenceRecord(frequency: "weekly", interval: 1)
        )
        await #expect {
            _ = try await Self.service(store).update(.init(targetId: Self.target, clearDue: true))
        } throws: { ($0 as? SmithError)?.code == "due_date_required_for_repeat" }
        let clearedBoth = try await Self.service(store).update(
            .init(targetId: Self.target, clearDue: true, clearRecurrence: true)
        )
        #expect(clearedBoth.resolvedExitCode == .success)

        let isoSec = try Self.parse("2026-12-05T09:30:45Z")
        #expect(isoSec.components.second == 45 && isoSec.formatted == "2026-12-05T09:30:45Z")
        let dayAlarm = try RemindersChecks.alarm("tomorrow", now: Self.fixedNow, timeZone: Self.utc)
        #expect(dayAlarm.kind == "absolute" && dayAlarm.absoluteDate == "2026-12-02T09:00:00Z")

        let partialBatch = try await Self.service(store).setCompleted(
            targets: [Self.target, "FFFFFFFF-0000-4000-8000-999999999999"], completed: true
        )
        #expect(partialBatch.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(partialBatch.results.last?.status == "failed" && partialBatch.results.last?.retrySafe == nil)
    }
}

extension RemindersPublicWritesUnitTests {
    @Test("Street matches retain their first address segment across regions")
    func matchesStreetAddresses() {
        for (street, city) in [
            ("350 5th Ave", "New York"), ("1600 Amphitheatre Pkwy", "Mountain View"),
            ("Broadway & W 34th St", "New York"), ("10 Downing Street", "London"),
            ("221B Baker St", "London"), ("4 Chome-2-8 Shibakoen", "Tokyo")
        ] {
            #expect(LiveLocationTriggerResolver.isStreetLevel(
                firstSegment: " \(street) ", shortAddress: street, fullLine: "\(street.uppercased()), \(city)",
                cityName: city, regionName: nil))
        }
    }

    @Test("Localities, regions, landmarks and postcodes do not qualify as street matches")
    func rejectsNonStreetMatches() {
        // The short and full representations need not share a street prefix.
        let cases: [AddressParts] = [
            .init("New York", "New York", "New York, NY", "NEW YORK", "US"),
            .init("Brooklyn", "Brooklyn", "Brooklyn, NY", "Brooklyn", "US"),
            .init("Tokyo", "Tokyo", "Tokyo, Japan", "Tokyo", "Japan"),
            .init("California", "California", "California", nil, "US"),
            .init("United States", "United States", "United States, North America", nil, "UNITED STATES"),
            .init("SoHo", "SoHo", "New York, NY", "New York", "US"),
            .init("Central Park", "Central Park", "New York, NY", "New York", "US"),
            .init("10001", "10001", "New York, NY 10001", "New York", "US"),
            .init("SW1A 2AA", "SW1A 2AA", "London SW1A 2AA", "London", "UK"),
            .init(nil, nil, nil, nil, nil), .init(" ", "", " , Sample City", nil, nil),
            .init("Sample St", nil, nil, nil, nil), .init("District", "City", "District, City", "city", nil)
        ]
        for parts in cases {
            #expect(!LiveLocationTriggerResolver.isStreetLevel(
                firstSegment: parts.first, shortAddress: parts.short, fullLine: parts.full,
                cityName: parts.city, regionName: parts.region))
        }
    }

    private struct AddressParts {
        let first: String?
        let short: String?
        let full: String?
        let city: String?
        let region: String?

        init(_ first: String?, _ short: String?, _ full: String?, _ city: String?, _ region: String?) {
            self.first = first
            self.short = short
            self.full = full
            self.city = city
            self.region = region
        }
    }
}
