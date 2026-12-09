import CobbleCalendar
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Calendar Pruning Acceptance Lock (S-06..S-10)")
struct CalendarPruningAcceptanceLockTests {
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z") ?? Date()

    @Test("S-06: CLI rejects removed shortcut subcommands and --dry-run on calendar writes")
    func cliRejectsShortcutsAndDryRun() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-cal-lock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rejectedCommands: [[String]] = [
            ["calendar", "today", "--direct"],
            ["calendar", "tomorrow", "--direct"],
            ["calendar", "week", "--direct"],
            ["calendar", "next", "3", "--direct"],
            ["calendar", "past", "3", "--direct"],
            ["calendar", "create", "--title", "Standup", "--start", "2026-12-10T10:00:00Z",
             "--end", "2026-12-10T11:00:00Z", "--dry-run", "--direct"],
            ["calendar", "update", "evt-1", "--title", "Updated", "--dry-run", "--direct"],
            ["calendar", "delete", "evt-1", "--dry-run", "--direct"]
        ]
        for args in rejectedCommands {
            let run = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(
                run.exitCode == SmithExitCode.usageError.rawValue,
                "Expected usage_error (exit 2) for \(args.joined(separator: " ")), got \(run.exitCode): \(run.stdout)"
            )
        }
    }

    @Test("S-07 & S-08: All-day create emits flat id/title receipt and exclusive next-midnight end everywhere")
    func allDayCreateEmitsFlatReceiptAndExclusiveNextMidnightEnd() throws {
        let store = FixtureCalendarStore(
            calendars: [CalendarInfo(id: "cal-work", title: "Work", source: "iCloud", writable: true)]
        )
        let service = CalendarService(
            store: store,
            contactResolver: ContactResolver(store: FixtureContactStore()),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )

        let page = try service.create(CalendarCreateRequest(
            title: "Design Offsite",
            start: "2026-12-16",
            end: "2026-12-18",
            allDay: true,
            calendar: "Work"
        ))
        let rendered = try SmithRenderer.renderList(page)
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        let receipt = try #require((root["results"] as? [[String: Any]])?.first)
        #expect((receipt["id"] as? String)?.isEmpty == false)
        #expect(receipt["title"] as? String == "Design Offsite")
        #expect(receipt["dryRun"] == nil)

        let expectedEnd = "2026-12-19T00:00:00Z"
        let eventObj = try #require(receipt["event"] as? [String: Any])
        #expect(receipt["end"] as? String == expectedEnd)
        #expect(receipt["endWeekday"] as? String == "Saturday")
        #expect(eventObj["end"] as? String == expectedEnd)

        let changes = try #require(receipt["changes"] as? [[String: Any]])
        let endChange = changes.first { ($0["field"] as? String) == "end" }
        #expect(endChange?["after"] as? String == expectedEnd)

        let fetched = try service.get(
            id: try #require(receipt["id"] as? String),
            view: .full
        )
        let fetchedJSON = try #require(
            try JSONSerialization.jsonObject(with: try SmithRenderer.renderList(fetched).stdout) as? [String: Any]
        )
        let fetchedItem = try #require((fetchedJSON["results"] as? [[String: Any]])?.first)
        #expect(fetchedItem["end"] as? String == expectedEnd)
    }

    @Test("S-10: events and search reject windows over 4 calendar years and summary get skips Contacts lookups")
    func fourYearSpanCapAndSummarySkipsContacts() throws {
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z"))
        let end = try #require(ISO8601DateFormatter().date(from: "2026-12-10T11:00:00Z"))
        let event = CalendarEventRecord(
            eventIdentifier: "evt-summary-1",
            externalIdentifier: "ext-summary-1",
            title: "Sync",
            startDate: start,
            endDate: end,
            occurrenceDate: start,
            isDetached: false,
            allDay: false,
            calendarId: "cal-work",
            calendarTitle: "Work",
            source: "iCloud",
            isRecurring: false,
            attendees: [CalendarParticipant(name: "Sam", email: "sam@example.test")]
        )
        let store = FixtureCalendarStore(
            calendars: [CalendarInfo(id: "cal-work", title: "Work", source: "iCloud", writable: true)],
            events: [event]
        )
        let contacts = FixtureContactStore(cards: [
            ContactCard(id: "c-1", displayName: "Sam Rivera", emailHandles: ["sam@example.test"])
        ])
        let service = CalendarService(
            store: store,
            contactResolver: ContactResolver(store: contacts),
            timeZone: Self.utc,
            now: { Self.fixedNow }
        )

        let eventsErr = #expect(throws: SmithError.self) {
            _ = try service.events(from: "2026-01-01", to: "2031-01-01")
        }
        #expect(eventsErr?.code == "usage_error" && eventsErr?.exitCode == SmithExitCode.usageError)

        let searchErr = #expect(throws: SmithError.self) {
            _ = try service.search(query: "Sync", from: "2026-01-01", to: "2031-01-01")
        }
        #expect(searchErr?.code == "usage_error" && searchErr?.exitCode == SmithExitCode.usageError)

        _ = try service.get(id: "evt-summary-1", view: .summary)
        #expect(contacts.enumerateCallCount == 0 && contacts.targetedEmailLookups.isEmpty)
    }
}
