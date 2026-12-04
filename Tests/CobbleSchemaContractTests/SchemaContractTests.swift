import CobbleCalendar
import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

/// Each representative `--full` response must validate against the schema `cobble schema` emits for its
/// command, so a model field that drifts from its hand-built schema fails CI.
@Suite("cobble schema matches representative --full responses")
struct SchemaContractTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let schema: [String]
        let response: @Sendable () throws -> String
        var testDescription: String { schema.joined(separator: " ") }
    }

    static let cases: [Case] = [
        Case(schema: ["calendar", "today"]) {
            let output = try SchemaFixtures.calendarService().today()
            return try SmithJSON.encodeToString(SmithEnvelope(meta: output.meta, results: output.results), full: true)
        },
        Case(schema: ["calendar", "calendars"]) {
            let output = try SchemaFixtures.calendarService().calendars()
            return try SmithJSON.encodeToString(SmithEnvelope(meta: output.meta, results: output.results), full: true)
        },
        Case(schema: ["messages", "unread"]) {
            let item = ConversationReadItem(
                id: "iMessage;-;+14155550188", type: "single", unread: true, unreadCount: 1,
                participants: [MessageParticipant(handle: "+14155550188", name: "Sample Person")]
            )
            let meta = SmithMeta(command: "messages unread", contactsAccess: "granted", automatedHidden: 0)
            return try SmithJSON.encodeToString(SmithResponseEnvelope(meta: meta, results: [item]), full: true)
        }
    ]

    @Test("Fixture response validates against its emitted schema", arguments: cases)
    func responseMatchesSchema(_ testCase: Case) async throws {
        let violations = try await JSONSchemaChecker.violations(response: testCase.response(), command: testCase.schema)
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }

    @Test("The Calendar fixture populates both coverage arrays")
    func calendarFixtureCoversReadAndSkipped() throws {
        let meta = try SchemaFixtures.calendarService().today().meta
        #expect(!meta.calendarsRead.isEmpty)
        #expect(!meta.calendarsSkipped.isEmpty)
    }
}

private enum SchemaFixtures {
    /// Tuesday: the weekday Work Calendar is read and the weekend Club Calendar is skipped.
    static func calendarService() -> CalendarService {
        let start = Date(timeIntervalSince1970: 1_796_133_600) // 2026-12-01T14:00:00Z
        let events = [
            CalendarEventRecord(
                eventIdentifier: "evt-1", title: "Design Review", startDate: start,
                endDate: start.addingTimeInterval(3_600), calendarId: "cal-work", calendarTitle: "Work",
                source: "Fastmail"
            )
        ]
        return CalendarService(
            store: FixtureCalendarStore(calendars: [
                CalendarInfo(id: "cal-work", title: "Work", source: "Fastmail"),
                CalendarInfo(id: "cal-club", title: "Club", source: "iCloud")
            ], events: events),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            config: CobbleCalendarConfig(calendars: [
                CobbleCalendarSelectionRule(title: "Work", source: "Fastmail", days: [.mon, .tue, .wed, .thu, .fri]),
                CobbleCalendarSelectionRule(title: "Club", source: "iCloud", days: [.sat, .sun])
            ]),
            timeZone: TimeZone(identifier: "UTC") ?? .current,
            now: { start.addingTimeInterval(-3_600) }
        )
    }
}
