import SmithTestSupport
import Foundation
import CobbleCalendar
import SmithCore
import Testing

@Suite("Calendar read edge cases")
struct CalendarReadsUnitTests {
    private static let studio = CalendarInfo(id: "studio", title: "Studio", source: "Local")
    private static let shared = CalendarInfo(id: "shared", title: "Studio", source: "Shared")
    private static let eastern = TimeZone(identifier: "America/New_York") ?? .gmt

    @Test("Inclusive local dates span daylight saving and exclude the following midnight")
    func localDateWindow() throws {
        let store = FixtureCalendarStore(calendars: [Self.studio], events: [
            Self.event("inside", start: "2026-03-09T03:30:00Z", end: "2026-03-09T03:45:00Z"),
            Self.event("outside", start: "2026-03-09T04:00:00Z", end: "2026-03-09T04:30:00Z"),
            Self.event("prior", start: "2026-03-08T04:30:00Z", end: "2026-03-08T05:00:00Z")
        ])
        let service = CalendarService(store: store, timeZone: Self.eastern)
        let result = try service.events(from: "2026-03-08", to: "2026-03-08")
        #expect(result.results.map(\.title) == ["inside"])
        #expect(result.results.first?.start == "2026-03-08T23:30:00-04:00")
    }

    @Test("Calendar ranges reject invalid or reversed inputs", arguments: [
        ["tue", "2026-03-08"],
        ["2026-02-30", "2026-03-08"],
        ["2026-03-09", "2026-03-08"],
        ["2026-03-08T10:00:00.000900Z", "2026-03-08T10:00:00.000100Z"]
    ])
    func invalidRange(_ bounds: [String]) throws {
        let service = CalendarService(store: FixtureCalendarStore(), timeZone: .gmt)
        try expectError("usage_error", exit: .usageError) {
            _ = try service.events(from: bounds[0], to: bounds[1])
        }
    }

    @Test("A date with a midnight transition ends at the following local midnight")
    func midnightTransition() throws {
        let saoPaulo = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let store = FixtureCalendarStore(calendars: [Self.studio], events: [
            Self.event("inside", start: "2018-11-05T01:30:00Z", end: "2018-11-05T01:45:00Z"),
            Self.event("outside", start: "2018-11-05T02:00:00Z", end: "2018-11-05T02:30:00Z")
        ])
        let service = CalendarService(store: store, timeZone: saoPaulo, now: { Self.iso("2018-11-04T15:00:00Z") })
        #expect(try service.today().results.map(\.title) == ["inside"])
        #expect(try service.events(from: "2018-11-04", to: "2018-11-04").results.map(\.title) == ["inside"])
    }

    @Test("Failed reads preserve only successful coverage and fail when every read fails")
    func readFailures() throws {
        let store = FixtureCalendarStore(
            calendars: [Self.studio, Self.shared], failedCalendarIDs: [Self.shared.id]
        )
        let service = CalendarService(store: store, timeZone: .gmt)
        let partial = try service.events(from: "2026-03-08", to: "2026-03-08")
        #expect(partial.extras.calendarsRead?.map(\.id) == [Self.studio.id])
        #expect(partial.extras.calendarsSkipped?.map(\.title) == [Self.shared.title])
        #expect(partial.outcome.warnings?.isEmpty == false)
        #expect(partial.resolvedExitCode == .success)
        try expectError("calendar_read_failed", exit: .runtimeOrUncertainFailure) {
            _ = try service.today(options: CalendarReadOptions(calendars: ["Studio"], source: "Shared"))
        }
    }

    @Test("Explicit selectors bypass weekday rules and skipped-only reads have complete coverage")
    func calendarOverrides() throws {
        let config = CobbleCalendarConfig(calendars: [
            CobbleCalendarSelectionRule(title: Self.studio.title, source: Self.studio.source, days: [.mon])
        ])
        let service = CalendarService(
            store: FixtureCalendarStore(calendars: [Self.studio, Self.shared]),
            config: config, timeZone: .gmt, now: { Self.iso("2026-03-08T12:00:00Z") }
        )
        let skipped = try service.today()
        #expect(skipped.resolvedExitCode == .success)
        #expect(skipped.outcome.warnings == nil)
        #expect(skipped.extras.calendarsSkipped?.count == 1)
        #expect(skipped.extras.calendarsRead == nil)

        let selected = try service.today(
            options: CalendarReadOptions(calendars: ["Studio"], source: "Local", view: .full)
        )
        #expect(selected.extras.calendarsRead?.map(\.id) == [Self.studio.id])
        let all = try service.today(options: CalendarReadOptions(allCalendars: true, view: .full))
        #expect(Set(all.extras.calendarsRead?.map(\.id) ?? []) == [Self.studio.id, Self.shared.id])
    }

    @Test("Search reports exact default month bounds and applies pagination after matching")
    func searchMetadata() throws {
        let records = ["Studio A", "Studio B", "Other"].map {
            Self.event($0, start: "2026-03-08T15:00:00Z", end: "2026-03-08T16:00:00Z")
        }
        let service = CalendarService(
            store: FixtureCalendarStore(calendars: [Self.studio], events: records),
            timeZone: .gmt, now: { Self.iso("2026-03-08T12:00:00Z") }
        )
        let first = try service.search(query: "studio", options: CalendarReadOptions(limit: 1))
        #expect(first.extras.window == CalendarWindowMeta(from: "2025-09-08T12:00:00Z", to: "2026-09-08T12:00:00Z"))
        #expect(first.results.map(\.title) == ["Studio A"])
        let cursor = try #require(first.outcome.nextCursor)
        let rest = try service.search(query: "studio", options: CalendarReadOptions(cursor: cursor, all: true))
        #expect(rest.results.map(\.title) == ["Studio B"])
        #expect(rest.outcome.nextCursor == nil)
    }

    @Test("Detached occurrence ID retains the original date even when another occurrence starts at the moved time")
    func detachedOccurrence() throws {
        let original = Self.iso("2026-03-01T09:00:00Z")
        let moved = "2026-03-08T09:00:00Z"
        let end = "2026-03-08T10:00:00Z"
        let store = FixtureCalendarStore(calendars: [Self.studio], events: [
            Self.event("Regular", start: moved, end: end, occurrence: Self.iso(moved)),
            Self.event("Detached", start: moved, end: end, occurrence: original, detached: true)
        ])
        let service = CalendarService(store: store, timeZone: .gmt)
        let list = try service.events(from: "2026-03-08", to: "2026-03-08")
        #expect(Set(list.results.map(\.id)).count == 2)
        for row in list.results {
            #expect(try service.get(id: row.id).results.first?.title == row.title)
        }
    }

    @Test("Invalid cursor and non-positive day counts fail explicitly")
    func invalidOptions() throws {
        let service = CalendarService(store: FixtureCalendarStore(), timeZone: .gmt)
        try expectError("usage_error", exit: .usageError) {
            _ = try service.today(options: CalendarReadOptions(cursor: "invalid"))
        }
        try expectError("usage_error", exit: .usageError) { _ = try service.next(days: 0) }
        try expectError("usage_error", exit: .usageError) { _ = try service.past(days: -1) }
    }

    private func expectError(_ code: String, exit: SmithExitCode, operation: () throws -> Void) throws {
        do {
            try operation()
            Issue.record("Expected \(code)")
        } catch let error as SmithError {
            #expect(error.code == code)
            #expect(error.exitCode == exit)
        }
    }

    private static func event(
        _ title: String, start: String, end: String, occurrence: Date? = nil, detached: Bool = false
    ) -> CalendarEventRecord {
        CalendarEventRecord(
            eventIdentifier: occurrence == nil ? title : "series", title: title,
            startDate: iso(start), endDate: iso(end), occurrenceDate: occurrence, isDetached: detached,
            calendarId: studio.id, calendarTitle: studio.title, source: studio.source, isRecurring: occurrence != nil
        )
    }

    private static func iso(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value) ?? .distantPast
    }
}
