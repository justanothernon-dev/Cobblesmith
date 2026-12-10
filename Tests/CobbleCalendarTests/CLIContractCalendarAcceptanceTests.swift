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

    @Test("S-05, S-13, S-14 & S-15: Calendar summary omits detail keys, full restores them, and hits >=30% budget")
    func calendarSummaryVersusFullAndByteBudget() async throws {
        let service = Self.makeWeekService(failingCalendarID: nil)
        let summaryPage = try Self.week(service, CalendarReadOptions(view: .summary))
        let summaryRendered = try summaryPage.renderOutcomePage()
        #expect(summaryRendered.exitCode == 0 && summaryRendered.stderr.isEmpty)

        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
        )
        #expect(summaryRoot["meta"] == nil && summaryRoot["complete"] == nil)
        #expect(summaryRoot["calendarsSkipped"] == nil && summaryRoot["calendarsRead"] == nil)
        #expect(summaryRoot["window"] != nil)

        let firstSummary = try #require((summaryRoot["results"] as? [[String: Any]])?.first)
        #expect(firstSummary["calendarId"] == nil && firstSummary["availability"] == nil)
        #expect(firstSummary["notes"] == nil && firstSummary["url"] == nil)
        #expect(firstSummary["title"] as? String == "Architecture Sync")

        // Pre-cutover legacy envelope UTF-8 bytes measured on this 4-event week fixture: 1,236 bytes.
        #expect(summaryRendered.stdout.count * 100 <= 1_236 * 70)

        let fullPage = try Self.week(service, CalendarReadOptions(view: .full))
        let fullRendered = try fullPage.renderOutcomePage()
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any])
        #expect((fullRoot["calendarsRead"] as? [[String: Any]])?.count == 1)
        let firstFull = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect(firstFull["calendarId"] as? String == "cal-work")
        #expect(firstFull["availability"] as? String == "busy")
        #expect(firstFull["notes"] as? String == "Dial-in details and agenda doc.")

        let calendarsRendered = try (service.calendars()).renderOutcomePage()
        let calendarsRoot = try #require(
            try JSONSerialization.jsonObject(with: calendarsRendered.stdout) as? [String: Any]
        )
        let readOnlyCal = (calendarsRoot["results"] as? [[String: Any]])?.first { $0["id"] as? String == "cal-ro" }
        #expect(readOnlyCal?["writable"] as? Bool == false)
    }

    @Test("S-06: Failing Calendar selection exits 0 with line-1 warnings, calendarsSkipped, and calendarsRead")
    func failingCalendarCoverageGapExitsZeroWithLineOneWarnings() throws {
        let service = Self.makeWeekService(failingCalendarID: "cal-broken")
        let page = try Self.week(service, CalendarReadOptions(allCalendars: true, view: .summary))
        let rendered = try page.renderOutcomePage()
        #expect(rendered.exitCode == SmithExitCode.success.rawValue)
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        #expect(root["partial"] == nil && root["complete"] == nil)
        #expect((root["warnings"] as? [String])?.isEmpty == false)
        #expect((root["calendarsSkipped"] as? [[String: Any]])?.isEmpty == false)
        #expect((root["calendarsRead"] as? [[String: Any]])?.isEmpty == false)
        #expect((root["results"] as? [[String: Any]])?.count == 4)
    }

    @Test("Calendar write receipt omits false/empty keys and get --view summary omits detail fields")
    func calendarWriteReceiptAndSummaryGetOmitRedundantKeys() throws {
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

        let service = Self.makeWeekService(failingCalendarID: nil)
        let eventID = try #require(try Self.week(service).results.first?.id)
        let summaryGetRendered = try service.get(id: eventID, view: .summary).renderOutcomePage()
        let summaryGetRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryGetRendered.stdout) as? [String: Any]
        )
        let summaryItem = try #require((summaryGetRoot["results"] as? [[String: Any]])?.first)
        #expect(summaryItem["calendarId"] == nil && summaryItem["availability"] == nil)
    }

    private static func week(
        _ service: CalendarService, _ options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        try service.events(from: "2026-12-01", to: "2026-12-07", options: options)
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
