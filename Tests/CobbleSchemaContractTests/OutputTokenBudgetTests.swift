import CobbleCalendar
@testable import CobbleMail
import CobbleMessages
import CobblePhotos
import CobbleReminders
import Foundation
import SmithCore
import SmithTestSupport
import Testing

/// Tracks pre-cutover UTF-8 byte baselines for all 7 benchmark commands and enforces post-cutover ceilings
/// as each domain migrates onto `SmithRenderer` and `--view summary`.
@Suite("CLI Output UTF-8 Token Budget Baselines (S-15)")
struct OutputTokenBudgetTests {
    enum Baseline {
        static let doctorSummaryBytes = 1_135
        static let authorizeBytes = 584
        static let messagesOweBytes = 2_043
        static let mailSearchBytes = 1_915
        static let calendarWeekBytes = 818
        static let remindersTodayBytes = 985
        static let photosQueryBytes = 731
    }

    private static var fixturesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures", isDirectory: true)
    }

    @Test("Golden baseline fixture files exist, parse as valid JSON, and match recorded UTF-8 byte counts")
    func goldenFixturesMatchRecordedBaselines() throws {
        let recorded: [(String, Int)] = [
            ("doctor-summary.json", Baseline.doctorSummaryBytes),
            ("authorize.json", Baseline.authorizeBytes),
            ("messages-owe.json", Baseline.messagesOweBytes),
            ("mail-search.json", Baseline.mailSearchBytes),
            ("calendar-week.json", Baseline.calendarWeekBytes),
            ("reminders-today.json", Baseline.remindersTodayBytes),
            ("photos-query.json", Baseline.photosQueryBytes)
        ]

        for (fileName, expectedBytes) in recorded {
            let url = Self.fixturesDirectory.appendingPathComponent(fileName)
            let data = try Data(contentsOf: url)
            #expect(data.count == expectedBytes, "Fixture \(fileName) size changed: \(data.count) vs \(expectedBytes)")
            _ = try JSONSerialization.jsonObject(with: data)
        }
    }

    @Test("Mail search summary uses at most 55% of the baseline bytes on the same Emails")
    func mailSearchMeetsPostCutoverCeiling() throws {
        let data = try Data(contentsOf: Self.fixturesDirectory.appendingPathComponent("mail-search.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let fixture = try decoder.decode(MailSearchBaseline.self, from: data)
        let page = MailReadResult.emails(SmithPage(extras: MailOutcomeExtras(), results: fixture.results.map(\.item)))
        let bytes = try page.render().stdout.count
        #expect(bytes * 100 <= Baseline.mailSearchBytes * 55,
                "Expected Mail search <=55% of \(Baseline.mailSearchBytes) bytes, got \(bytes)")
    }

    @Test("Platform singletons meet post-cutover byte ceilings (doctor <=50%, authorize <=60%)")
    func platformSingletonsMeetPostCutoverCeilings() throws {
        let healthyHost = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [
                "com.apple.security.automation.apple-events",
                "com.apple.security.personal-information.addressbook",
                "com.apple.security.personal-information.calendars",
                "com.apple.security.personal-information.photos-library",
                "com.apple.security.temporary-exception.apple-events",
                "com.apple.security.cs.allow-unsigned-executable-memory"
            ],
            permissions: PermissionSummary(
                contacts: .notDetermined,
                calendars: .granted,
                photos: .granted,
                fullDiskAccess: .granted,
                accessibility: .granted,
                automation: .granted,
                extra: ["reminders": "granted"]
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: [
                "calendar", "cobblesmith-setup", "contacts", "mail",
                "photos", "reminders", "texting", "transcribe"
            ]
        )
        let env = FixtureSystemEnvironment(
            snapshot: healthyHost, isInteractiveTTY: true, contactsAfterPrompt: .granted
        )
        let emptyRegistry = DomainRegistry()

        let doctorSummary = try DoctorService(environment: env, registry: emptyRegistry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        let doctorBytes = try SmithRenderer.renderSingleton(doctorSummary).stdout.count
        #expect(
            doctorBytes * 100 <= Baseline.doctorSummaryBytes * 50,
            "Expected doctor <=50% of \(Baseline.doctorSummaryBytes) bytes, got \(doctorBytes)"
        )

        let authReport = try AuthorizeService(environment: env, registry: emptyRegistry)
            .authorize(executionMode: .permissionHost)
        let authBytes = try SmithRenderer.renderSingleton(authReport).stdout.count
        #expect(
            authBytes * 100 <= Baseline.authorizeBytes * 60,
            "Expected authorize <=60% of \(Baseline.authorizeBytes) bytes, got \(authBytes)"
        )
    }

    @Test("Calendar week summary meets the post-cutover ceiling (<=70% of the baseline)")
    func calendarWeekMeetsPostCutoverCeiling() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_796_457_600) // 2026-12-05T08:00:00Z
        let design = CalendarEventRecord(
            eventIdentifier: "evt-101", title: "Design Review", startDate: now.addingTimeInterval(21_600),
            endDate: now.addingTimeInterval(25_200), calendarId: "cal-work", calendarTitle: "Work", source: "iCloud",
            location: "Conference Room B", notes: "Review architecture diagrams and release checklist."
        )
        let travel = CalendarEventRecord(
            eventIdentifier: "evt-102", title: "Travel Day", startDate: now.addingTimeInterval(86_400),
            endDate: now.addingTimeInterval(172_800), allDay: true, calendarId: "cal-personal",
            calendarTitle: "Personal", source: "iCloud", notes: "Flight departs at 09:00.", availability: .free
        )
        let service = CalendarService(
            store: FixtureCalendarStore(calendars: [
                CalendarInfo(id: "cal-work", title: "Work", source: "iCloud"),
                CalendarInfo(id: "cal-personal", title: "Personal", source: "iCloud")
            ], events: [design, travel]),
            config: CobbleCalendarConfig(calendars: [
                CobbleCalendarSelectionRule(title: "Work", source: "iCloud"),
                CobbleCalendarSelectionRule(title: "Personal", source: "iCloud")
            ]),
            timeZone: utc,
            now: { now }
        )
        let page = try service.week()
        #expect(page.results.count == 2)
        let bytes = try page.renderOutcomePage().stdout.count
        #expect(
            bytes * 100 <= Baseline.calendarWeekBytes * 70,
            "Expected calendar week <=70% of \(Baseline.calendarWeekBytes) bytes, got \(bytes)"
        )
    }

    @Test("Photos query summary meets the post-cutover byte ceiling (<=70% of the pre-cutover baseline)")
    func photosQuerySummaryMeetsCeiling() throws {
        let page = SmithPage(
            outcome: SmithOutcome(total: 2),
            extras: PhotosOutcomeExtras(),
            results: PhotosSchemaFixtures.assets(view: .summary)
        )
        let bytes = try SmithRenderer.renderList(page).stdout.count
        #expect(
            bytes * 100 <= Baseline.photosQueryBytes * 70,
            "Expected photos query <=70% of \(Baseline.photosQueryBytes) bytes, got \(bytes)"
        )
    }

    @Test("messages owe summary meets the post-cutover byte ceiling (>=65% reduction)")
    func messagesOweMeetsPostCutoverCeiling() throws {
        let bytes = try SmithRenderer.renderList(MessagesFixtures.owePage(view: .summary)).stdout.count
        #expect(
            bytes * 100 <= Baseline.messagesOweBytes * 35,
            "Expected messages owe <=35% of \(Baseline.messagesOweBytes) bytes, got \(bytes)"
        )
    }

    @Test("Reminders today meets >=50% post-cutover UTF-8 byte reduction ceiling")
    func remindersTodayMeetsPostCutoverCeiling() throws {
        let longNote = String(repeating: "Confirm shipping address and attach invoice copy. ", count: 14)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let preBytes = try encoder.encode(RemindersBudgetBaseline.preCutoverToday(longNote: longNote)).count

        let clipped = SmithTextTruncation.truncate(longNote, maxCharacters: 500)
        let postCutoverSummary = SmithPage(
            extras: RemindersOutcomeExtras(
                window: RemindersWindowBounds(
                    kind: "today", start: "2026-12-05T00:00:00Z", end: "2026-12-05T23:59:59Z"
                )
            ),
            results: [
                ReminderRecord(
                    id: "rem-101", title: "Submit expense report", listId: "list-work", listTitle: "Work",
                    account: "iCloud", dueDate: "2026-12-05T17:00:00Z", notes: clipped.text,
                    notesTruncated: clipped.truncated, openSubtaskCount: 2
                ),
                ReminderRecord(
                    id: "rem-102", title: "Dry cleaning pickup", listId: "list-personal", listTitle: "Personal",
                    account: "iCloud", dueDate: "2026-12-05", allDay: true, flagged: true,
                    notes: "Pick up dry cleaning before 6 PM."
                )
            ]
        )
        let postBytes = try SmithRenderer.renderList(postCutoverSummary).stdout.count
        #expect(
            postBytes * 100 <= preBytes * 50,
            "Expected reminders today summary <=50% of \(preBytes) pre-cutover bytes, got \(postBytes)"
        )
    }
}

private enum RemindersBudgetBaseline {
    static func preCutoverToday(longNote: String) -> JSONValue {
        let storeFile = "Data-11111111-2222-3333-4444-555555555555.sqlite"
        let subtask1: JSONValue = .object([
            "allDay": .bool(false), "completed": .bool(false), "flagged": .bool(false),
            "id": .string("sub-101"), "title": .string("Attach hotel folio PDF")
        ])
        let subtask2: JSONValue = .object([
            "allDay": .bool(false), "completed": .bool(false), "flagged": .bool(false),
            "id": .string("sub-102"), "title": .string("Confirm cost center code")
        ])
        return .object([
            "meta": .object([
                "command": .string("reminders today"), "commit": .string("dev"), "fidelity": .string("sqlite_full"),
                "partial": .bool(false), "storesRead": .array([.string(storeFile)]), "version": .string("0.1.0"),
                "window": .object([
                    "end": .string("2026-12-05T23:59:59Z"), "kind": .string("today"),
                    "start": .string("2026-12-05T00:00:00Z")
                ])
            ]),
            "results": .array([
                .object([
                    "account": .string("iCloud"), "allDay": .bool(false), "completed": .bool(false),
                    "deepLink": .string("x-apple-reminderkit://REMCDReminder/rem-101"),
                    "dueDate": .string("2026-12-05T17:00:00Z"), "flagged": .bool(false), "id": .string("rem-101"),
                    "listId": .string("list-work"), "listTitle": .string("Work"), "notes": .string(longNote),
                    "notesTruncated": .bool(false), "openSubtaskCount": .int(2),
                    "richLinks": .array([.string("https://example.com/expenses/101")]),
                    "subtasks": .array([subtask1, subtask2]), "title": .string("Submit expense report"),
                    "urgent": .bool(false), "url": .string("https://example.com/expenses/101"),
                    "alarms": .array([.object(["kind": .string("relative"), "relativeOffsetSeconds": .int(-900)])])
                ]),
                .object([
                    "account": .string("iCloud"), "allDay": .bool(true), "completed": .bool(false),
                    "deepLink": .string("x-apple-reminderkit://REMCDReminder/rem-102"),
                    "dueDate": .string("2026-12-05"), "flagged": .bool(true), "id": .string("rem-102"),
                    "listId": .string("list-personal"), "listTitle": .string("Personal"),
                    "notes": .string("Pick up dry cleaning before 6 PM."), "notesTruncated": .bool(false),
                    "openSubtaskCount": .int(0), "subtasks": .array([]),
                    "title": .string("Dry cleaning pickup"), "urgent": .bool(false),
                    "alarms": .array([.object([
                        "absoluteDate": .string("2026-12-05T09:00:00Z"), "kind": .string("absolute")
                    ])])
                ])
            ])
        ])
    }
}

private struct MailSearchBaseline: Decodable {
    struct Participant: Decodable {
        let handle: String
        let displayName: String?

        var item: MailParticipant { MailParticipant(handle: handle, displayName: displayName) }
    }

    struct Email: Decodable {
        let account: String
        let emailId: String
        let internetMessageId: String?
        let subject: String?
        let summary: String?
        let dateReceived: Date?
        let read: Bool
        let flagged: Bool
        let sender: Participant?
        let recipients: [Participant]?

        var item: MailEmailItem {
            var email = MailEmailItem(
                rowID: 0, accountID: "fixture", mailboxPath: "INBOX", account: account, emailId: emailId,
                internetMessageId: internetMessageId, subject: subject, summary: summary, dateReceived: dateReceived,
                unread: read ? nil : true, flagged: flagged ? true : nil,
                sender: sender?.item, recipients: recipients?.map(\.item)
            )
            email.selectSummary()
            return email
        }
    }

    let results: [Email]
}
