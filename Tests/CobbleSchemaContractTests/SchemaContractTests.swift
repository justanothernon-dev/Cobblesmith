import CobbleCalendar
import CobbleContacts
import CobbleMessages
import CobblePhotos
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

/// Representative responses must validate against the schema `cobble schema` emits for their command and view.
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
        Case(schema: ["calendar", "today"], view: .summary) {
            try Self.rendered(SchemaFixtures.calendarService().today())
        },
        Case(schema: ["calendar", "today"], view: .full) {
            try Self.rendered(SchemaFixtures.calendarService().today(options: CalendarReadOptions(view: .full)))
        },
        Case(schema: ["calendar", "calendars"], view: .summary) {
            try Self.rendered(SchemaFixtures.calendarService().calendars())
        },
        Case(schema: ["calendar", "get"], view: .full) {
            let service = SchemaFixtures.calendarService()
            let id = try #require(try service.today().results.first?.id)
            return try Self.rendered(service.get(id: id))
        },
        Case(schema: ["calendar", "delete"], view: .summary) {
            let service = SchemaFixtures.calendarService()
            let id = try #require(try service.today().results.first?.id)
            return try Self.rendered(service.delete(CalendarDeleteRequest(id: id, dryRun: true)))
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
        Case(schema: ["photos", "query"], view: .summary) {
            try PhotosSchemaFixtures.render(PhotosSchemaFixtures.assets(view: .summary))
        },
        Case(schema: ["photos", "query"], view: .full) {
            try PhotosSchemaFixtures.render(PhotosSchemaFixtures.assets(view: .full))
        },
        Case(schema: ["photos", "albums"], view: .summary) {
            try PhotosSchemaFixtures.render(PhotosSchemaFixtures.albums(view: .summary))
        },
        Case(schema: ["photos", "albums"], view: .full) {
            try PhotosSchemaFixtures.render(PhotosSchemaFixtures.albums(view: .full))
        },
        Case(schema: ["photos", "libraries"]) {
            try PhotosSchemaFixtures.render([PhotoLibraryInfo(
                path: "/Volumes/Sample/Archive.photoslibrary", name: "Archive", isSystemLibrary: false
            )], libraryPath: "/Volumes/Sample/Archive.photoslibrary")
        },
        Case(schema: ["photos", "duplicates"], view: .summary) {
            let assets = PhotosSchemaFixtures.assets(view: .summary)
            return try PhotosSchemaFixtures.render(
                [PhotosSchemaFixtures.group(assets, view: .summary)], reclaimable: 42
            )
        },
        Case(schema: ["photos", "duplicates"], view: .full) {
            let assets = PhotosSchemaFixtures.assets(view: .full)
            return try PhotosSchemaFixtures.render(
                [PhotosSchemaFixtures.group(assets, view: .full)], reclaimable: 42
            )
        },
        Case(schema: ["scope", "revoke"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "revoked": .bool(true)
            ]])
            return try #require(String(data: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        }
    ] + contactsCases

    private static var contactsCases: [Case] {
        OutputView.allCases.flatMap { view in
            let isFull = view == .full
            let compact = ContactsCompactCard(
                id: "card-1", displayName: "Sample Card",
                givenName: isFull ? "Sample" : "", familyName: isFull ? "Card" : ""
            )
            let card = ContactsFullCard(
                id: "card-1", displayName: "Sample Card", givenName: "Sample", groups: ["Team"]
            )
            let summary = ContactsFullCard(id: card.id, displayName: card.displayName)
            let duplicates = ContactsDuplicateGroup(
                handle: "sample@fixture.example", kind: "email", contacts: [
                    ContactsDuplicateMember(id: card.id, displayName: card.displayName),
                    ContactsDuplicateMember(id: "card-2", displayName: "Other Card")
                ]
            )
            let preview = SmithOutcome(dryRun: true)
            let pages: [(String, any SmithRenderablePage)] = [
                ("find", SmithPage(outcome: SmithOutcome(total: 1), results: [compact])),
                ("get", SmithPage(results: [isFull ? card : summary])),
                ("duplicates", SmithPage(extras: ContactsOutcomeExtras(cardsScanned: 2), results: [duplicates])),
                ("create", SmithPage(outcome: preview, results: [card])),
                ("update", SmithPage(outcome: preview, results: [
                    ContactsUpdateReceipt(id: card.id, changedFields: [], before: card, after: card)
                ])),
                ("delete", SmithPage(outcome: preview, results: [
                    ContactsDeleteReceipt(id: card.id, displayName: card.displayName, deleted: false)
                ]))
            ]
            return pages.map { verb, page in
                Case(schema: ["contacts", verb], view: view) {
                    try #require(String(data: try page.renderOutcomePage().stdout, encoding: .utf8))
                }
            }
        }
    }

    @Test("Summary schema rejects full-only Contact Card fields")
    func contactsFindSummarySchemaRejectsFullOnlyFields() async throws {
        let response = """
        {"total":1,"results":[{"id":"card-1","displayName":"Sample Card","givenName":"Sample"}]}
        """
        let violations = try await JSONSchemaChecker.violations(response: response, command: ["contacts", "find"])
        #expect(violations == ["$.results[0]: undeclared property givenName"])
        #expect(try await JSONSchemaChecker.violations(
            response: response, command: ["contacts", "find"], view: .full
        ).isEmpty)
    }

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

    @Test("The Calendar fixture reports the skipped Calendar and reads it only in full view")
    func calendarFixtureCoversReadAndSkipped() throws {
        let service = SchemaFixtures.calendarService()
        let summary = try service.today()
        #expect(summary.extras.calendarsRead == nil)
        #expect(summary.extras.calendarsSkipped?.isEmpty == false)
        #expect(try service.today(options: CalendarReadOptions(view: .full)).extras.calendarsRead?.isEmpty == false)
    }

    static func rendered<Page: SmithRenderablePage>(_ page: Page) throws -> String {
        try #require(String(bytes: page.renderOutcomePage().stdout, encoding: .utf8))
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
