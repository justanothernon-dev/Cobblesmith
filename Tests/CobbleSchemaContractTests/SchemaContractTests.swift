import CobbleCalendar
@testable import CobbleMail
import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

/// Each representative response must validate against the schema `cobble schema` emits for its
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
        Case(schema: ["mail", "search"], view: .summary) {
            try SchemaFixtures.mailResponse(view: .summary)
        },
        Case(schema: ["mail", "search"], view: .full) {
            try SchemaFixtures.mailResponse(view: .full)
        },
        Case(schema: ["mail", "get"], view: .summary) {
            try SchemaFixtures.mailResponse(view: .summary)
        },
        Case(schema: ["mail", "get"]) {
            try SchemaFixtures.mailResponse(view: .full, bodyDownloaded: true)
        },
        Case(schema: ["mail", "thread"], view: .full) {
            try SchemaFixtures.mailResponse(view: .full, bodyDownloaded: false)
        },
        Case(schema: ["mail", "mailboxes", "get"]) {
            let mailbox = MailboxItem(account: "work", path: "INBOX", kind: "physical", totalCount: 2, unreadCount: 0)
            let result = MailReadResult.mailboxes(SmithPage(extras: MailOutcomeExtras(), results: [mailbox]))
            return try #require(String(data: try result.render().stdout, encoding: .utf8))
        },
        Case(schema: ["mail", "index", "status"]) {
            try SchemaFixtures.mailIndexResponse(.absent)
        },
        Case(schema: ["mail", "index", "sync"]) {
            try SchemaFixtures.mailIndexResponse(SchemaFixtures.presentMailIndex)
        },
        Case(schema: ["mail", "index", "rebuild"]) {
            try SchemaFixtures.mailIndexResponse(SchemaFixtures.presentMailIndex)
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
        let platformTargets = [["doctor"], ["doctor", "--view", "full"], ["authorize"], ["stop-host"]]
        let mailTargets = ["status", "sync", "rebuild"].map { ["mail", "index", $0] }
        for target in platformTargets + mailTargets {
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
            if target.first == "mail" {
                let violations = JSONSchemaChecker.violations(of: ["present": false, "error": [:]], against: schema)
                #expect(violations == ["$: undeclared property error"])
            }
        }
    }

    @Test("The default Mail search schema excludes full-view fields")
    func mailSearchSummaryRejectsFullResponse() async throws {
        let violations = try await JSONSchemaChecker.violations(
            response: SchemaFixtures.mailResponse(view: .full), command: ["mail", "search"]
        )
        #expect(violations == ["$.results[0]: undeclared property internetMessageId"])
    }

    @Test("The Calendar fixture populates both coverage arrays")
    func calendarFixtureCoversReadAndSkipped() throws {
        let meta = try SchemaFixtures.calendarService().today().meta
        #expect(!meta.calendarsRead.isEmpty)
        #expect(!meta.calendarsSkipped.isEmpty)
    }
}

private enum SchemaFixtures {
    static let presentMailIndex = MailBodyIndexStatus(
        present: true, storeVersion: "V10", watermarkRowId: 42, pendingCount: 0
    )

    static func mailIndexResponse(_ status: MailBodyIndexStatus) throws -> String {
        try #require(String(data: try SmithRenderer.renderSingleton(status).stdout, encoding: .utf8))
    }

    static func mailResponse(view: OutputView, bodyDownloaded: Bool? = nil) throws -> String {
        let date = Date(timeIntervalSince1970: 1_796_133_600)
        var item = MailEmailItem(
            rowID: 42, accountID: "fixture", mailboxPath: "INBOX", account: "work", emailId: "V10:42",
            internetMessageId: "update@example.test", subject: "Status update",
            summary: bodyDownloaded == true ? nil : String(repeating: "Project update. ", count: 15),
            dateReceived: date, unread: true, flagged: true,
            sender: MailParticipant(handle: "sender@example.test", displayName: "Project Desk"), recipients: nil,
            body: bodyDownloaded == true ? "Status update details" : nil, bodyDownloaded: bodyDownloaded,
            bodyState: bodyDownloaded.map { $0 ? .complete : .bodyNotDownloaded }
        )
        if view == .summary { item.selectSummary() }
        let result = MailReadResult.emails(SmithPage(
            outcome: SmithOutcome(warnings: ["Mail index last updated at \(date.ISO8601Format()) (>1h ago)."]),
            extras: MailOutcomeExtras(syncedAt: date, newestDateReceived: date), results: [item]
        ))
        return try #require(String(data: try result.render().stdout, encoding: .utf8))
    }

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
