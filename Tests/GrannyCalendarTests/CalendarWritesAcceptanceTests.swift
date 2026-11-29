import Foundation
import GrannyCalendar
import GrannyCore
import Testing

@Suite("Calendar Safe Create, Update, and Delete Acceptance")
struct CalendarWritesAcceptanceTests {
    // 2026-12-01 is Tuesday in UTC.
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    private static func iso(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value) ?? Date()
    }

    private static func sampleCalendars() -> [CalendarInfo] {
        [
            CalendarInfo(id: "cal-work-fm", title: "Work", source: "Fastmail", writable: true),
            CalendarInfo(id: "cal-team-fm", title: "Team", source: "Fastmail", writable: true),
            CalendarInfo(id: "cal-work-ic", title: "Work", source: "iCloud", writable: true),
            CalendarInfo(id: "cal-ro", title: "Holidays", source: "Subscriptions", writable: false)
        ]
    }

    @Test("Create enforces calendar_required, ambiguous_target, and --dry-run weekday preview")
    func createGuardsAndDryRunPreview() throws {
        let store = FixtureCalendarStore(calendars: Self.sampleCalendars())
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        do {
            _ = try service.create(CalendarCreateRequest(
                title: "No Calendar",
                start: "2026-12-02T10:00:00Z",
                end: "2026-12-02T11:00:00Z"
            ))
            Issue.record("Expected calendar_required when neither --calendar nor defaultCalendar is set")
        } catch let err as GrannyError {
            #expect(err.code == "calendar_required")
            #expect(err.exitCode == .usageError)
        }

        do {
            _ = try service.create(CalendarCreateRequest(
                title: "Ambiguous",
                start: "2026-12-02T10:00:00Z",
                end: "2026-12-02T11:00:00Z",
                calendar: "Work"
            ))
            Issue.record("Expected ambiguous_target when multiple Calendar Sources match Work")
        } catch let err as GrannyError {
            #expect(err.code == "ambiguous_target")
            #expect(err.exitCode == .ambiguousTarget)
            #expect(err.candidates?.compactMap(\.source).sorted() == ["Fastmail", "iCloud"])
        }

        let dryRun = try service.create(CalendarCreateRequest(
            title: "Architecture Review",
            start: "2026-12-02T10:00:00Z",
            end: "2026-12-02T11:00:00Z",
            calendar: "Work",
            source: "Fastmail",
            alarms: ["15m"],
            repeatFrequency: .weekly,
            repeatCount: 4,
            dryRun: true
        ))
        #expect(dryRun.meta.dryRun == true)
        #expect(dryRun.results.first?.startWeekday == "Wednesday")
        #expect(dryRun.results.first?.source == "Fastmail")
        #expect(store.mutations.isEmpty)
    }

    @Test("Create commits alarms and recurrence and verifies persisted read-back")
    func createCommitAndReadBackVerification() throws {
        let store = FixtureCalendarStore(calendars: Self.sampleCalendars())
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        let committed = try service.create(CalendarCreateRequest(
            title: "Architecture Review",
            start: "2026-12-02T10:00:00Z",
            end: "2026-12-02T11:00:00Z",
            calendar: "Work",
            source: "Fastmail",
            location: "Room 4",
            notes: "Bring roadmap",
            url: "https://example.com/review",
            availability: .tentative,
            alarms: ["15m", "1h"],
            repeatFrequency: .weekly,
            repeatCount: 4
        ))
        #expect(committed.exitCode == .success)
        #expect(committed.results.first?.event?.title == "Architecture Review")
        #expect(committed.results.first?.event?.alarms.count == 2)
        #expect(committed.results.first?.event?.recurrence?.frequency == .weekly)
        #expect(committed.results.first?.event?.recurrence?.occurrenceCount == 4)
        #expect(store.mutations.count == 1)

        let failStore = FixtureCalendarStore(calendars: Self.sampleCalendars(), failReadBackAfterCreate: true)
        let defaultCfg = GrannyCalendarConfig(
            defaultCalendar: GrannyCalendarDefaultTarget(title: "Team", source: "Fastmail")
        )
        let failService = CalendarService(
            store: failStore,
            config: defaultCfg,
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )
        #expect(throws: GrannyError.self) {
            _ = try failService.create(CalendarCreateRequest(
                title: "Ghost Event",
                start: "2026-12-03T10:00:00Z",
                end: "2026-12-03T11:00:00Z"
            ))
        }
    }

    @Test("Update blocks cross-source moves, attendee mutations, and read-only calendars")
    func updateSafetyRefusals() throws {
        let store = Self.makeUpdateFixtureStore()
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        do {
            _ = try service.update(CalendarUpdateRequest(id: "evt-1", calendar: "Work", source: "iCloud"))
            Issue.record("Expected cross_source_move_unsupported")
        } catch let err as GrannyError {
            #expect(err.code == "cross_source_move_unsupported")
            let mentionsReason = err.message.localizedCaseInsensitiveContains("attendee")
                || err.message.localizedCaseInsensitiveContains("id")
            #expect(mentionsReason)
        }

        do {
            _ = try service.update(CalendarUpdateRequest(id: "evt-1", attendees: ["casey@example.com"]))
            Issue.record("Expected unsupported_public_eventkit on attendee mutation")
        } catch let err as GrannyError {
            #expect(err.code == "unsupported_public_eventkit")
            let mentionsGoogle = err.message.localizedCaseInsensitiveContains("google calendar")
                || err.remediation?.localizedCaseInsensitiveContains("google calendar") == true
            #expect(mentionsGoogle)
        }

        do {
            _ = try service.update(CalendarUpdateRequest(id: "evt-ro", title: "Edited Holiday"))
            Issue.record("Expected read-only calendar refusal")
        } catch let err as GrannyError {
            #expect(err.exitCode == .permissionOrGuardBlocked)
        }
    }

    @Test("Update previews attendees and diffs in --dry-run and moves in place within the same Calendar Source")
    func updateDryRunAndSameSourceMove() throws {
        let store = Self.makeUpdateFixtureStore()
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        let preview = try service.update(CalendarUpdateRequest(
            id: "evt-1",
            title: "Client Sync Updated",
            calendar: "Team",
            source: "Fastmail",
            clearAlarms: true,
            dryRun: true
        ))
        #expect(preview.meta.dryRun == true)
        #expect(preview.results.first?.startWeekday == "Tuesday")
        #expect(preview.results.first?.existingAttendees.count == 1)
        #expect(preview.results.first?.changes.isEmpty == false)
        #expect(store.mutations.isEmpty)

        let moved = try service.update(CalendarUpdateRequest(
            id: "evt-1",
            title: "Client Sync Updated",
            calendar: "Team",
            source: "Fastmail",
            clearAlarms: true
        ))
        #expect(moved.results.first?.event?.calendar == "Team")
        #expect(moved.results.first?.event?.alarms.isEmpty == true)
        #expect(store.mutations.count == 1)
    }

    @Test("Recurring update and delete default to --span this and apply --span future only when explicit")
    func recurringOccurrenceSpanThisVsFuture() throws {
        let dates = ["2026-12-01T16:00:00Z", "2026-12-08T16:00:00Z", "2026-12-15T16:00:00Z"].map(Self.iso)
        let events = dates.map { date in
            CalendarEventRecord(
                eventIdentifier: "rec-1",
                externalIdentifier: "ext-rec-1",
                title: "Standup",
                startDate: date,
                endDate: date.addingTimeInterval(1800),
                occurrenceDate: date,
                calendarId: "cal-work-fm",
                calendarTitle: "Work",
                source: "Fastmail",
                isRecurring: true,
                recurrence: CalendarRecurrence(frequency: .weekly)
            )
        }
        let store = FixtureCalendarStore(calendars: Self.sampleCalendars(), events: events)
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        let listed = try service.events(from: "2026-12-01", to: "2026-12-20")
        #expect(listed.results.count == 3)
        let secondOccurrenceID = listed.results[1].id

        let singleUpdate = try service.update(CalendarUpdateRequest(
            id: secondOccurrenceID,
            title: "Standup (Special)"
        ))
        #expect(singleUpdate.results.first?.span == "this")
        #expect(store.mutations.last?.span == .this)
        #expect(store.allEvents.filter { $0.title == "Standup (Special)" }.count == 1)
        #expect(store.allEvents.filter { $0.title == "Standup" }.count == 2)

        let dryDelete = try service.delete(CalendarDeleteRequest(id: secondOccurrenceID, span: .future, dryRun: true))
        #expect(dryDelete.meta.dryRun == true)
        #expect(dryDelete.results.first?.deleted == false)
        #expect(store.allEvents.count == 3)

        let futureDelete = try service.delete(CalendarDeleteRequest(id: secondOccurrenceID, span: .future))
        #expect(futureDelete.results.first?.deleted == true)
        #expect(store.mutations.last?.span == .future)
        #expect(store.allEvents.count == 1)
    }

    @Test("CLI exposes create, update, and delete subcommands under granny calendar")
    func cliExposesWriteSubcommands() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            root.appendingPathComponent(".build/debug/granny"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            Issue.record("Expected built granny binary")
            return
        }
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = ["calendar", "--help"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0)
        #expect(stdout.contains("create"))
        #expect(stdout.contains("update"))
        #expect(stdout.contains("delete"))
    }

    private static func makeUpdateFixtureStore() -> FixtureCalendarStore {
        let existing = CalendarEventRecord(
            eventIdentifier: "evt-1",
            title: "Client Sync",
            startDate: Self.iso("2026-12-01T14:00:00Z"),
            endDate: Self.iso("2026-12-01T15:00:00Z"),
            calendarId: "cal-work-fm",
            calendarTitle: "Work",
            source: "Fastmail",
            alarms: [CalendarAlarm(relativeOffsetSeconds: -900, label: "-15m")],
            attendees: [CalendarParticipant(name: "Morgan Lee", email: "morgan@example.com", status: "accepted")]
        )
        let roEvent = CalendarEventRecord(
            eventIdentifier: "evt-ro",
            title: "Holiday",
            startDate: Self.iso("2026-12-25T00:00:00Z"),
            endDate: Self.iso("2026-12-26T00:00:00Z"),
            allDay: true,
            calendarId: "cal-ro",
            calendarTitle: "Holidays",
            source: "Subscriptions"
        )
        return FixtureCalendarStore(calendars: Self.sampleCalendars(), events: [existing, roEvent])
    }
}
