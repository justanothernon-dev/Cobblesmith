import CobbleCalendar
import CobbleMessages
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
        Case(schema: ["messages", "owe"], view: .summary) { try MessagesFixtures.oweJSON(view: .summary) },
        Case(schema: ["messages", "owe"], view: .full) { try MessagesFixtures.oweJSON(view: .full) },
        Case(schema: ["messages", "unread"]) { try MessagesFixtures.oweJSON(view: .summary) },
        Case(schema: ["messages", "thread"], view: .full) { try MessagesFixtures.oweJSON(view: .full) },
        Case(schema: ["messages", "mark-read"]) {
            let page = SmithPage(
                results: [WriteReceiptItem(conversationId: "iMessage;-;+14155550188", status: "uncertain",
                                           retrySafe: false, markedRead: false, warning: "mark_read_unconfirmed")],
                hasBatchPartialFailure: true
            )
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["messages", "watch"]) {
            #"{"conversationId":"c1","highWaterRowId":10,"contactsAccess":"granted","replayed":0,"#
                + #""timestamp":"2026-12-05T14:00:00Z","type":"ready"}"#
        },
        Case(schema: ["messages", "watch"]) {
            #"{"conversationId":"c1","message":{"at":"2026-12-05T14:00:00Z","#
                + #""from":{"handle":"+14155550188","name":"Sample Person"},"id":"m1","#
                + #""reactions":[{"count":1,"emoji":"😂","senders":["Sample Person"]}],"text":"hi"},"#
                + #""rowId":11,"timestamp":"2026-12-05T14:00:00Z","type":"message.upserted"}"#
        },
        Case(schema: ["messages", "watch"]) {
            #"{"conversationId":"c1","messageId":"m1","#
                + #""reaction":{"emoji":"👍","sender":{"handle":"+14155550188","name":"Sample Person"}},"#
                + #""timestamp":"2026-12-05T14:00:00Z","type":"reaction.upserted"}"#
        },
        Case(schema: ["messages", "watch"]) {
            #"{"conversationId":"c1","muted":false,"participants":[{"handle":"+14155550188"}],"pinned":false,"#
                + #""timestamp":"2026-12-05T14:00:00Z","type":"conversation.updated","unread":true}"#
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

/// Invented 26-member untitled group with two speakers and three identical Reactions.
enum MessagesFixtures {
    static func oweItem(view: OutputView) -> ConversationReadItem {
        let first = MessageParticipant(handle: "+14155551001", name: "Member 01")
        let second = MessageParticipant(handle: "+14155551002", name: "Member 02")
        let attachment = MessageAttachmentItem(
            id: "att-101", type: "file", path: view == .full ? "/tmp/agenda.pdf" : nil,
            mime: view == .full ? "application/pdf" : nil, fileName: "agenda.pdf",
            fileSize: view == .full ? 184_320 : nil
        )
        let turns = [
            MessageTurn(from: first, messages: [MessageItem(
                id: "msg-201", timestamp: "2026-12-05T14:10:00Z",
                text: "Are we still on for the Friday dinner reservation?", attachments: [attachment],
                reactions: [MessageReactionGroup(
                    count: 3, emoji: "😂", senders: ["Member 02", "Member 03", "Member 04"]
                )]
            )]),
            MessageTurn(from: second, messages: [MessageItem(
                id: "msg-202", timestamp: "2026-12-05T14:12:00Z", text: "Yes, table for six at 7:30 PM works for me."
            )])
        ]
        let everyone = view == .full ? [first, second] : nil
        return ConversationReadItem(
            id: "iMessage;+;chat900001", type: "group", label: "Member 02, Member 01, Member 03",
            participantCount: 26, latestMessageId: "msg-202", unread: true, unreadCount: 2,
            participants: everyone, turns: turns
        )
    }

    static func owePage(view: OutputView) -> SmithPage<MessagesOutcomeExtras, ConversationReadItem> {
        SmithPage(extras: MessagesOutcomeExtras(), results: [oweItem(view: view)])
    }

    static func oweJSON(view: OutputView) throws -> String {
        try #require(String(data: try SmithRenderer.renderList(owePage(view: view)).stdout, encoding: .utf8))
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
