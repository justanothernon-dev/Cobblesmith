import CobbleCalendar
import CobbleMessages
import CobbleReminders
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

/// Each representative `--full` response must validate against the schema `cobble schema` emits for its
/// command, so a model field that drifts from its hand-built schema fails CI.
@Suite("cobble schema matches representative responses")
struct SchemaContractTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let schema: [String]
        let view: OutputView?
        let response: @Sendable () throws -> String

        init(schema: [String], view: OutputView? = nil, response: @escaping @Sendable () throws -> String) {
            self.schema = schema
            self.view = view
            self.response = response
        }

        var testDescription: String {
            let base = schema.joined(separator: " ")
            return view.map { "\(base) (\($0.rawValue))" } ?? base
        }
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
        },
        Case(schema: ["doctor"], view: .summary) {
            let report = try DoctorService(
                environment: FixtureSystemEnvironment(snapshot: SchemaFixtures.doctorSnapshot),
                registry: DomainRegistry()
            ).evaluate(executionMode: .permissionHost, view: .summary)
            return try #require(String(data: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["doctor"], view: .full) {
            let report = try DoctorService(
                environment: FixtureSystemEnvironment(snapshot: SchemaFixtures.doctorSnapshot),
                registry: DomainRegistry()
            ).evaluate(executionMode: .permissionHost, view: .full)
            return try #require(String(data: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["authorize"]) {
            let env = FixtureSystemEnvironment(
                snapshot: SchemaFixtures.doctorSnapshot,
                isInteractiveTTY: true,
                contactsAfterPrompt: .granted
            )
            let report = try AuthorizeService(environment: env, registry: DomainRegistry())
                .authorize(executionMode: .permissionHost)
            return try #require(String(data: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["stop-host"]) {
            let receipt = PermissionHostStopResult(stopped: true, wasRunning: false, hint: "Already stopped.")
            return try #require(String(data: try SmithRenderer.renderSingleton(receipt).stdout, encoding: .utf8))
        },
        Case(schema: ["scope", "create"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "token": .string("cbl_sample_token"),
                "createdAt": .string("2026-12-05T14:00:00Z"),
                "envHint": .string("export COBBLE_SCOPE_TOKEN=cbl_sample_token"),
                "domains": .object(["contacts": .object(["level": .string("r")])])
            ]])
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["scope", "list"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "createdAt": .string("2026-12-05T14:00:00Z"),
                "domains": .object(["contacts": .object(["level": .string("r")])])
            ]])
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["scope", "revoke"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "revoked": .bool(true)
            ]])
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "today"], view: .summary) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(
                    window: RemindersWindowBounds(
                        kind: "today", start: "2026-12-05T00:00:00Z", end: "2026-12-06T00:00:00Z"
                    )
                ),
                results: [ReminderRecord(
                    id: "AAAAAAAA-0000-4000-8000-000000000003", title: "Draft brief", listId: "L-1",
                    listTitle: "Studio Ops", account: "iCloud",
                    section: ReminderSectionSummary(id: "S-1", title: "Morning"),
                    dueDate: "2026-12-05T15:00:00Z", urgent: true, notes: "Clipped text…",
                    notesTruncated: true, tags: ["launch"], openSubtaskCount: 2
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "today"], view: .full) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(
                    window: RemindersWindowBounds(
                        kind: "today", start: "2026-12-05T00:00:00Z", end: "2026-12-06T00:00:00Z"
                    )
                ),
                results: [ReminderRecord(
                    id: "AAAAAAAA-0000-4000-8000-000000000003", title: "Draft brief", listId: "L-1",
                    listTitle: "Studio Ops", account: "iCloud",
                    section: ReminderSectionSummary(id: "S-1", title: "Morning"),
                    dueDate: "2026-12-05T15:00:00Z", urgent: true, notes: "Full note text.",
                    url: "https://example.com/spec", richLinks: ["https://example.com/spec"], tags: ["launch"],
                    subtasks: [ReminderSubtaskSummary(id: "S-2", title: "Subtask")], openSubtaskCount: 1,
                    deepLink: "x-apple-reminderkit://REMCDReminder/AAAAAAAA-0000-4000-8000-000000000003"
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "lists"]) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(),
                results: [ReminderListRecord(
                    id: "L-1", title: "Studio Ops", account: "iCloud", pinned: true, openCount: 3, completedCount: 1
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "smart-lists"], view: .summary) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(),
                results: [ReminderSmartListRecord(
                    id: "SL-1", title: "Today", kind: "built_in", smartListType: "today", pinned: true
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "smart-lists"], view: .full) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(),
                results: [ReminderSmartListRecord(
                    id: "SL-1", title: "Launch Radar", kind: "custom", smartListType: "custom",
                    filterEncoding: "json", filterSummary: "tag: launch"
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "templates"], view: .summary) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(),
                results: [ReminderTemplateRecord(id: "T-1", title: "Release", sectionCount: 2, itemCount: 4)]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "templates"], view: .full) {
            let page = SmithPage(
                extras: RemindersOutcomeExtras(),
                results: [ReminderTemplateRecord(
                    id: "T-1", title: "Release", sectionCount: 1, itemCount: 1,
                    sections: [ReminderSectionSummary(id: "S-1", title: "Prep")], itemTitles: ["Cut tag"]
                )]
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["reminders", "complete"]) {
            let page = SmithPage(
                results: [
                    ReminderWriteReceipt(
                        action: "complete", status: "verified", id: "AAAAAAAA-0000-4000-8000-000000000010",
                        title: "Draft brief", listId: "L-1", listTitle: "Studio Ops"
                    ),
                    ReminderWriteReceipt(
                        action: "complete", status: "uncertain", id: "BBBBBBBB-0000-4000-8000-000000000011",
                        retrySafe: false, committedFields: [], failedFields: ["completed"],
                        error: ReminderInlineError(code: "reminders_write_uncertain", message: "Readback failed.")
                    )
                ],
                hasBatchPartialFailure: true
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        }
    ]

    @Test("Fixture response validates against its emitted schema", arguments: cases)
    func responseMatchesSchema(_ testCase: Case) async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: testCase.response(),
            command: testCase.schema,
            view: testCase.view
        )
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }

    @Test("No singleton schema declares a top-level error property")
    func singletonSchemasProhibitTopLevelError() async throws {
        let binary = try await TestCLI.buildIfMissing()
        for target in [["doctor"], ["doctor", "--view", "full"], ["authorize"], ["stop-host"]] {
            let emitted = try await TestProcess.run(
                executable: binary, arguments: ["schema"] + target, standardInput: .nullDevice
            )
            #expect(emitted.exitCode == 0)
            let schema = try #require(
                try JSONSerialization.jsonObject(with: Data(emitted.stdout.utf8)) as? [String: Any]
            )
            let props = schema["properties"] as? [String: Any] ?? [:]
            #expect(props["error"] == nil, "Singleton schema \(target) must not declare top-level error")
            #expect(props["meta"] == nil && props["results"] == nil)
        }
    }

    @Test("The Calendar fixture populates both coverage arrays")
    func calendarFixtureCoversReadAndSkipped() throws {
        let meta = try SchemaFixtures.calendarService().today().meta
        #expect(!meta.calendarsRead.isEmpty)
        #expect(!meta.calendarsSkipped.isEmpty)
    }
}

private enum SchemaFixtures {
    static let doctorSnapshot = SystemSnapshot(
        bundleIdentifier: "dev.cobblesmith.Cobblesmith",
        appBundlePath: "/Applications/Cobblesmith.app",
        executionMode: .permissionHost,
        signatureKind: .localCertificate,
        signingIdentity: "Cobblesmith Local Code Signing",
        entitlements: ["com.apple.security.personal-information.addressbook"],
        permissions: PermissionSummary(
            contacts: .notDetermined,
            calendars: .granted,
            photos: .granted,
            fullDiskAccess: .granted,
            accessibility: .granted,
            automation: .onDemand,
            extra: ["reminders": "granted"]
        ),
        phoneNumberMetadataReady: true,
        bundledSkills: ["calendar", "contacts", "mail", "photos", "reminders", "texting", "transcribe"]
    )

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
