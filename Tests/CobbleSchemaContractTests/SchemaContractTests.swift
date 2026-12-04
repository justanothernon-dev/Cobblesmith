import CobbleCalendar
import CobbleContacts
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

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let cases: [Case] = [
        Case(schema: ["calendar", "today"]) {
            let output = try SchemaFixtures.calendarService().today()
            return try SmithJSON.encodeToString(SmithEnvelope(meta: output.meta, results: output.results), full: true)
        },
        Case(schema: ["calendar", "calendars"]) {
            let output = try SchemaFixtures.calendarService().calendars()
            return try SmithJSON.encodeToString(SmithEnvelope(meta: output.meta, results: output.results), full: true)
        },
        Case(schema: ["contacts", "get"]) {
            let output = try ContactsService(repository: SchemaFixtures.contacts).get(id: "card-1")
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
        let response = try JSONSerialization.jsonObject(with: Data(try testCase.response().utf8))
        let binary = try await Self.cobbleBinary()
        let emitted = try await TestProcess.run(executable: binary, arguments: ["schema"] + testCase.schema,
                                                standardInput: .nullDevice)
        #expect(emitted.exitCode == 0)
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(emitted.stdout.utf8)) as? [String: Any])
        let violations = JSONSchemaChecker.violations(of: response, against: schema)
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }

    @Test("The Calendar fixture populates both coverage arrays")
    func calendarFixtureCoversReadAndSkipped() throws {
        let meta = try SchemaFixtures.calendarService().today().meta
        #expect(!meta.calendarsRead.isEmpty)
        #expect(!meta.calendarsSkipped.isEmpty)
    }

    private static func cobbleBinary() async throws -> URL {
        let candidates = [".build/debug/cobble", ".build/arm64-apple-macosx/debug/cobble"]
            .map { repoRoot.appendingPathComponent($0) }
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        _ = try await TestProcess.run(executable: URL(fileURLWithPath: "/usr/bin/env"),
                                      arguments: ["swift", "build", "--product", "cobble"],
                                      workingDirectory: repoRoot)
        return try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) })
    }
}

private enum SchemaFixtures {
    static let contacts = FixtureContactsRepository(cards: [
        ContactsFullCard(
            id: "card-1", displayName: "Sample Person", givenName: "Sample", familyName: "Person",
            phones: [ContactsLabeledPhone(label: "mobile", value: "+14155550188", normalized: "+14155550188")],
            emails: [ContactsLabeledValue(label: "work", value: "sample@fixture.example")]
        )
    ])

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
