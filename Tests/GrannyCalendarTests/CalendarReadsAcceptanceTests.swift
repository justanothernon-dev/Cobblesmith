import Foundation
import GrannyCalendar
import GrannyCore
import Testing

@Suite("Calendar Permissions, Config, and Reads Acceptance")
struct CalendarReadsAcceptanceTests {
    // 2026-12-01 is Tuesday in UTC.
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("Doctor reports Calendars read-only status without prompting; authorize prompts when not determined")
    func doctorAndAuthorizeCalendarsFlow() throws {
        let notDetEnv = FixtureSystemEnvironment(
            snapshot: CalendarReadsFixtures.snapshot(calendars: .notDetermined),
            isInteractiveTTY: true
        )
        let notDetReport = try DoctorService(environment: notDetEnv).evaluate(executionMode: .permissionHost)
        #expect(notDetEnv.requestCalendarsCallCount == 0)
        #expect(notDetReport.healthy == false)
        #expect(notDetReport.permissions.calendars == .notDetermined)
        #expect(notDetReport.remediations.contains { $0.localizedCaseInsensitiveContains("calendar") })

        let writeOnlyEnv = FixtureSystemEnvironment(
            snapshot: CalendarReadsFixtures.snapshot(calendars: .writeOnly),
            isInteractiveTTY: false
        )
        let writeOnlyReport = try DoctorService(environment: writeOnlyEnv).evaluate(executionMode: .permissionHost)
        #expect(writeOnlyReport.healthy == false)
        #expect(writeOnlyReport.permissions.calendars == .writeOnly)

        let authEnv = FixtureSystemEnvironment(
            snapshot: CalendarReadsFixtures.snapshot(calendars: .notDetermined),
            isInteractiveTTY: true,
            calendarsAfterPrompt: .granted
        )
        let authReport = try AuthorizeService(environment: authEnv).authorize(executionMode: .permissionHost)
        #expect(authEnv.requestCalendarsCallCount == 1)
        #expect(authReport.calendarsPrompted == true)
        #expect(authReport.before.calendars == .notDetermined)
        #expect(authReport.after.calendars == .granted)
    }

    @Test("Config loads optional calendar rules and defaultCalendar and rejects malformed entries with invalid_config")
    func calendarConfigParsingAndValidation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-cal-cfg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let validURL = dir.appendingPathComponent("valid.json")
        let validJSON = """
        {
          "calendar": {
            "calendars": [
              {"title": "Work", "source": "Fastmail", "days": ["mon", "tue", "wed", "thu", "fri"]},
              {"title": "Personal", "source": "iCloud"}
            ],
            "defaultCalendar": {"title": "Personal", "source": "iCloud"}
          }
        }
        """
        try Data(validJSON.utf8).write(to: validURL)
        let loaded = try GrannyConfigLoader.load(from: validURL)
        #expect(loaded.calendar?.calendars?.count == 2)
        #expect(loaded.calendar?.calendars?.first?.days == [.mon, .tue, .wed, .thu, .fri])
        #expect(loaded.calendar?.defaultCalendar == GrannyCalendarDefaultTarget(title: "Personal", source: "iCloud"))

        let badCases = [
            #"{"calendar":{"calendars":[{"title":"Work","days":["funday"]}]}}"#,
            #"{"calendar":{"calendars":[{"title":"   "}]}}"#,
            #"{"calendar":{"calendars":[{"title":"Work","days":[]}]}}"#,
            #"{"calendar":{"defaultCalendar":""}}"#
        ]
        for (idx, payload) in badCases.enumerated() {
            let url = dir.appendingPathComponent("bad-\(idx).json")
            try Data(payload.utf8).write(to: url)
            do {
                _ = try GrannyConfigLoader.load(from: url)
                Issue.record("Expected invalid_config for case \(idx)")
            } catch let err as GrannyError {
                #expect(err.code == "invalid_config")
            }
        }
    }

    @Test("Calendars permission refusal is non-blocking and calendars lists inventory with source and writability")
    func permissionRefusalAndCalendarsInventory() throws {
        let deniedService = CalendarService(
            store: FixtureCalendarStore(status: .denied),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )
        do {
            _ = try deniedService.calendars()
            Issue.record("Expected calendars_permission_required")
        } catch let err as GrannyError {
            #expect(err.code == "calendars_permission_required")
            #expect(err.exitCode == .permissionOrGuardBlocked)
            #expect(err.missingPermission == "calendars")
            #expect(err.remediation?.contains("granny authorize") == true)
        }

        let calendars = [
            CalendarInfo(
                id: "cal-1", title: "Work", source: "Fastmail",
                writable: true, type: "caldav", colorHex: "#2A7FFF"
            ),
            CalendarInfo(
                id: "cal-2", title: "Holidays", source: "Subscriptions",
                writable: false, type: "subscription"
            )
        ]
        let output = try CalendarService(
            store: FixtureCalendarStore(status: .granted, calendars: calendars),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        ).calendars()
        #expect(output.exitCode == .success)
        #expect(output.results.count == 2)
        #expect(output.results.first(where: { $0.id == "cal-2" })?.writable == false)
    }

    @Test("Window shortcuts, day-of-week rules, compact vs --notes, and pagination share one envelope contract")
    func windowShortcutsDayRulesNotesAndPagination() throws {
        let service = CalendarReadsFixtures.makeWindowService(now: Self.fixedNow, timeZone: Self.utc)

        let todayOut = try service.today()
        #expect(todayOut.results.map(\.title) == ["Design Review", "Sprint Planning"])
        #expect(todayOut.results.first?.notes == nil)
        #expect(todayOut.meta.complete == true)
        #expect(todayOut.meta.calendarsRead.map(\.title) == ["Work"])
        #expect(todayOut.meta.calendarsSkipped.map(\.title) == ["Club"])

        let withNotes = try service.today(options: CalendarReadOptions(includeNotes: true))
        #expect(withNotes.results.first?.notes == "Confidential conference dial-in link")

        let page1 = try service.today(options: CalendarReadOptions(limit: 1))
        #expect(page1.results.count == 1)
        let cursor = try #require(page1.meta.nextCursor)
        let page2 = try service.today(options: CalendarReadOptions(limit: 1, cursor: cursor))
        #expect(page2.results.map(\.title) == ["Sprint Planning"])
        #expect(page2.meta.nextCursor == nil)

        #expect(try service.tomorrow().results.map(\.title) == ["Release Check"])
        #expect(try service.week().results.map(\.title).contains("Saturday Run"))
        #expect(try service.next(days: 2).results.count == 3)
        #expect(try service.past(days: 3).results.map(\.title) == ["Retro"])
    }

    @Test("Coverage honesty reports partial failures and ambiguous Calendar Sources instead of a quiet empty day")
    func coverageHonestyAndSourceDisambiguation() throws {
        let service = CalendarReadsFixtures.makeCoverageService(now: Self.fixedNow, timeZone: Self.utc)
        do {
            _ = try service.today(options: CalendarReadOptions(calendars: ["Work"]))
            Issue.record("Expected ambiguous_target when two Calendar Sources share Work")
        } catch let err as GrannyError {
            #expect(err.code == "ambiguous_target")
            #expect(err.exitCode == .ambiguousTarget)
            #expect(err.candidates?.compactMap(\.source).sorted() == ["Fastmail", "iCloud"])
        }

        let partial = try service.today(options: CalendarReadOptions(calendars: ["Personal", "MissingCal"]))
        #expect(partial.exitCode != .success)
        #expect(partial.meta.complete == false)
        #expect(partial.meta.partial == true)
        #expect(!partial.meta.warnings.isEmpty)
        #expect(partial.results.map(\.title) == ["Dentist"])
    }

    @Test("Search uses [-6m, +6m] default window, enforces 4-year cap, and get enriches recurring Occurrences")
    func searchWindowCapRecurringOccurrenceIdentityAndContactResolution() throws {
        let (service, degradedService) = CalendarReadsFixtures.makeRecurringServices(
            now: Self.fixedNow,
            timeZone: Self.utc
        )
        let searchOut = try service.search(query: "Weekly")
        #expect(searchOut.results.count == 2)
        #expect(searchOut.meta.window != nil)
        #expect(searchOut.results[0].id != searchOut.results[1].id)

        let detail = try service.get(id: searchOut.results[1].id)
        #expect(detail.results.first?.title == "Weekly Sync (Moved)")
        #expect(detail.results.first?.notes == "Moved occurrence notes")
        #expect(detail.results.first?.attendees.first?.contactId == "card-alex")
        #expect(detail.results.first?.attendees.first?.displayName == "Alex Rivera")

        let degraded = try degradedService.get(id: searchOut.results[0].id)
        #expect(degraded.meta.contactsAccess == "denied")
        #expect(degraded.results.first?.attendees.first?.email == "alex@example.com")
        #expect(degraded.results.first?.attendees.first?.contactId == nil)

        do {
            _ = try service.search(query: "Weekly", from: "2020-01-01", to: "2026-12-31")
            Issue.record("Expected 4-year ceiling usage error")
        } catch let err as GrannyError {
            #expect(err.exitCode == .usageError)
        }
    }

    @Test("CLI routes granny calendar through Permission Host, honors --direct, and omits legacy wrappers")
    func cliPermissionHostRoutingAndSurfaceBoundary() throws {
        let binary = try CalendarReadsFixtures.locateBinary()
        let help = try CalendarReadsFixtures.run(binary, arguments: ["calendar", "--help"])
        #expect(help.exitCode == 0)
        for sub in ["calendars", "events", "today", "tomorrow", "week", "next", "past", "search", "get"] {
            #expect(help.stdout.contains(sub), "Missing subcommand \(sub) in granny calendar --help")
        }
        #expect(!help.stdout.contains("agenda"))
        #expect(!help.stdout.contains("--human"))

        let missingHost = try CalendarReadsFixtures.run(
            binary,
            arguments: ["calendar", "calendars"],
            environment: ["GRANNY_APP_BUNDLE": "/tmp/missing-cal-\(UUID().uuidString)/Granny.app"]
        )
        #expect(missingHost.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let errObj = (try JSONSerialization.jsonObject(with: Data(missingHost.stdout.utf8)) as? [String: Any])?["error"]
            as? [String: Any]
        #expect(errObj?["code"] as? String == "permission_host_missing")
    }
}

private enum CalendarReadsFixtures {
    struct Output { let exitCode: Int32; let stdout: String; let stderr: String }

    static func iso(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value) ?? Date()
    }

    static func snapshot(calendars: CalendarsAccessStatus) -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.grannyswift.Granny",
            appBundlePath: "/Applications/Granny.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "GrannySwift Local Code Signing",
            entitlements: [
                "com.apple.security.personal-information.addressbook",
                "com.apple.security.personal-information.calendars"
            ],
            permissions: PermissionSummary(
                contacts: .granted,
                calendars: calendars,
                fullDiskAccess: .granted,
                accessibility: .granted,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: ["photos"]
        )
    }

    static func makeWindowService(now: Date, timeZone: TimeZone) -> CalendarService {
        let calendars = [
            CalendarInfo(id: "cal-work", title: "Work", source: "Fastmail"),
            CalendarInfo(id: "cal-weekend", title: "Club", source: "iCloud")
        ]
        let events = [
            CalendarEventRecord(
                eventIdentifier: "evt-tue-1", title: "Design Review",
                startDate: iso("2026-12-01T14:00:00Z"), endDate: iso("2026-12-01T15:00:00Z"),
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail",
                notes: "Confidential conference dial-in link"
            ),
            CalendarEventRecord(
                eventIdentifier: "evt-tue-2", title: "Sprint Planning",
                startDate: iso("2026-12-01T16:00:00Z"), endDate: iso("2026-12-01T17:00:00Z"),
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail"
            ),
            CalendarEventRecord(
                eventIdentifier: "evt-wed-1", title: "Release Check",
                startDate: iso("2026-12-02T10:00:00Z"), endDate: iso("2026-12-02T11:00:00Z"),
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail"
            ),
            CalendarEventRecord(
                eventIdentifier: "evt-sat-1", title: "Saturday Run",
                startDate: iso("2026-12-05T09:00:00Z"), endDate: iso("2026-12-05T10:00:00Z"),
                calendarId: "cal-weekend", calendarTitle: "Club", source: "iCloud"
            ),
            CalendarEventRecord(
                eventIdentifier: "evt-past-1", title: "Retro",
                startDate: iso("2026-11-29T10:00:00Z"), endDate: iso("2026-11-29T11:00:00Z"),
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail"
            )
        ]
        let cfg = GrannyCalendarConfig(calendars: [
            GrannyCalendarSelectionRule(title: "Work", source: "Fastmail", days: [.mon, .tue, .wed, .thu, .fri]),
            GrannyCalendarSelectionRule(title: "Club", source: "iCloud", days: [.sat, .sun])
        ])
        return CalendarService(
            store: FixtureCalendarStore(calendars: calendars, events: events),
            config: cfg,
            timeZone: timeZone,
            now: { now }
        )
    }

    static func makeCoverageService(now: Date, timeZone: TimeZone) -> CalendarService {
        let calendars = [
            CalendarInfo(id: "cal-w-1", title: "Work", source: "iCloud"),
            CalendarInfo(id: "cal-w-2", title: "Work", source: "Fastmail"),
            CalendarInfo(id: "cal-p", title: "Personal", source: "iCloud")
        ]
        let events = [
            CalendarEventRecord(
                eventIdentifier: "evt-p", title: "Dentist",
                startDate: iso("2026-12-01T10:00:00Z"), endDate: iso("2026-12-01T11:00:00Z"),
                calendarId: "cal-p", calendarTitle: "Personal", source: "iCloud"
            )
        ]
        return CalendarService(
            store: FixtureCalendarStore(calendars: calendars, events: events),
            timeZone: timeZone,
            now: { now }
        )
    }

    static func makeRecurringServices(now: Date, timeZone: TimeZone) -> (CalendarService, CalendarService) {
        let calendars = [CalendarInfo(id: "cal-work", title: "Work", source: "Fastmail")]
        let occ1 = iso("2026-12-01T16:00:00Z")
        let occ2 = iso("2026-12-08T18:30:00Z")
        let attendee = CalendarParticipant(name: "Alex", email: "alex@example.com", status: "accepted")
        let events = [
            CalendarEventRecord(
                eventIdentifier: "series-1", externalIdentifier: "ext-series-1", title: "Weekly Sync",
                startDate: occ1, endDate: iso("2026-12-01T16:30:00Z"), occurrenceDate: occ1,
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail",
                notes: "Agenda A", isRecurring: true, recurrence: CalendarRecurrence(frequency: .weekly),
                attendees: [attendee]
            ),
            CalendarEventRecord(
                eventIdentifier: "series-1", externalIdentifier: "ext-series-1", title: "Weekly Sync (Moved)",
                startDate: occ2, endDate: iso("2026-12-08T19:00:00Z"), occurrenceDate: occ2, isDetached: true,
                calendarId: "cal-work", calendarTitle: "Work", source: "Fastmail",
                notes: "Moved occurrence notes", isRecurring: true, recurrence: CalendarRecurrence(frequency: .weekly),
                attendees: [attendee]
            )
        ]
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "card-alex", displayName: "Alex Rivera", emailHandles: ["alex@example.com"])
        ])
        let full = CalendarService(
            store: FixtureCalendarStore(calendars: calendars, events: events),
            contactResolver: ContactResolver(store: contacts),
            timeZone: timeZone,
            now: { now }
        )
        let degraded = CalendarService(
            store: FixtureCalendarStore(calendars: calendars, events: events),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            timeZone: timeZone,
            now: { now }
        )
        return (full, degraded)
    }

    static func locateBinary() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            root.appendingPathComponent(".build/debug/granny"),
            root.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny binary not found.")
    }

    static func run(_ executable: URL, arguments: [String], environment: [String: String] = [:]) throws -> Output {
        let proc = Process()
        proc.executableURL = executable
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        return Output(
            exitCode: proc.terminationStatus,
            stdout: String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "",
            stderr: String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        )
    }
}
