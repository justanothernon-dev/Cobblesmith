import CobbleCalendar
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Calendar Acceptance (S-05, S-06, S-13, S-14, S-15)")
struct CLIContractCalendarAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T13:00:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    // A week of list items stays compact and well under the old envelope's size.
    @Test("S-05, S-13, S-14 & S-15: Calendar list omits detail keys and hits >=30% budget")
    func calendarListAndByteBudget() throws {
        let service = Self.makeWeekService(failingCalendarID: nil)
        let rendered = try Self.week(service).renderOutcomePage()
        #expect(rendered.exitCode == 0 && rendered.stderr.isEmpty)

        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        #expect(root["meta"] == nil && root["complete"] == nil)
        #expect(root["calendarsSkipped"] == nil && root["calendarsRead"] == nil)
        #expect(root["window"] != nil)

        let first = try #require((root["results"] as? [[String: Any]])?.first)
        #expect(first["calendarId"] == nil && first["availability"] == nil)
        #expect(first["notes"] == nil && first["url"] == nil)
        #expect(first["title"] as? String == "Architecture Sync")

        // Pre-cutover legacy envelope UTF-8 bytes measured on this 4-event week fixture: 1,236 bytes.
        #expect(rendered.stdout.count * 100 <= 1_236 * 70)

        let calendarsRendered = try (service.calendars()).renderOutcomePage()
        let calendarsRoot = try #require(
            try JSONSerialization.jsonObject(with: calendarsRendered.stdout) as? [String: Any]
        )
        let readOnlyCal = (calendarsRoot["results"] as? [[String: Any]])?.first { $0["id"] as? String == "cal-ro" }
        #expect(readOnlyCal?["writable"] as? Bool == false)
    }

    @Test("S-06: Failing Calendar selection exits 0 with line-1 warnings, and calendarsSkipped")
    func failingCalendarCoverageGapExitsZeroWithLineOneWarnings() throws {
        let service = Self.makeWeekService(failingCalendarID: "cal-broken")
        let page = try Self.week(service, CalendarReadOptions(allCalendars: true))
        let rendered = try page.renderOutcomePage()
        #expect(rendered.exitCode == SmithExitCode.success.rawValue)
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        #expect(root["partial"] == nil && root["complete"] == nil)
        #expect((root["warnings"] as? [String])?.isEmpty == false)
        #expect((root["calendarsSkipped"] as? [[String: Any]])?.isEmpty == false)
        #expect(root["calendarsRead"] == nil)
        #expect((root["results"] as? [[String: Any]])?.count == 4)
    }

    @Test("Calendar write receipt omits false and empty keys")
    func calendarWriteReceiptOmitsRedundantKeys() throws {
        let calReceipt = CalendarWriteReceipt(
            action: "delete", id: "E-1", title: "Sync", deleted: true, calendar: "Work", calendarId: "C-1",
            source: "iCloud", start: "2026-12-02T10:00:00Z", end: "2026-12-02T11:00:00Z",
            startWeekday: "Wednesday", endWeekday: "Wednesday"
        )
        let calPage = SmithPage(extras: CalendarOutcomeExtras(), results: [calReceipt])
        let calRoot = try #require(
            try JSONSerialization.jsonObject(with: try SmithRenderer.renderList(calPage).stdout) as? [String: Any]
        )
        let calObj = try #require((calRoot["results"] as? [[String: Any]])?.first)
        #expect(calObj["occurrenceDate"] == nil && calObj["changes"] == nil && calObj["existingAttendees"] == nil)

    }

    private static func week(
        _ service: CalendarService, _ options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        try service.list(from: "2026-12-01", to: "2026-12-07", options: options)
    }

    private static func makeWeekService(failingCalendarID: String?) -> CalendarService {
        var calendars = [
            CalendarInfo(id: "cal-work", title: "Work", source: "Fastmail", writable: true),
            CalendarInfo(id: "cal-ro", title: "Holidays", source: "Subscriptions", writable: false)
        ]
        if let failingCalendarID {
            calendars.append(CalendarInfo(id: failingCalendarID, title: "Team", source: "Exchange", writable: true))
        }
        let events = (0..<4).map { idx in
            let start = fixedNow.addingTimeInterval(Double(idx + 1) * 3_600)
            return CalendarEventRecord(
                eventIdentifier: "evt-\(idx + 1)",
                title: idx == 0 ? "Architecture Sync" : "Session \(idx + 1)",
                startDate: start,
                endDate: start.addingTimeInterval(3_600),
                calendarId: "cal-work",
                calendarTitle: "Work",
                source: "Fastmail",
                location: "Room 4B",
                notes: "Dial-in details and agenda doc.",
                url: "https://meet.example.com/\(idx + 1)",
                availability: .busy
            )
        }
        let failingSet: Set<String> = failingCalendarID.map { [$0] } ?? []
        let store = FixtureCalendarStore(
            status: .granted,
            calendars: calendars,
            events: events,
            failedCalendarIDs: failingSet
        )
        return CalendarService(
            store: store,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            config: CobbleCalendarConfig(calendars: [
                CobbleCalendarSelectionRule(title: "Work", source: "Fastmail")
            ]),
            timeZone: utc,
            now: { fixedNow }
        )
    }
}
