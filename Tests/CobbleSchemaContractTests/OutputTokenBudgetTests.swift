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
        static let remindersTodayBytes = 2_060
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

    @Test("Notes attachment preview adds only one compact field to the export receipt")
    func notesExportPreviewTokenBudget() throws {
        let original = try NotesSchemaFixtures.attachmentsExportJSON()
        let preview = try NotesSchemaFixtures.attachmentsExportJSON(preview: true)
        #expect(!original.contains(#""preview""#))
        #expect(preview.utf8.count - original.utf8.count == #","preview":true"#.utf8.count)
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
                "calendar", "cobblesmith-setup", "contacts", "mail", "notes",
                "photos", "reminders", "texting", "transcribe"
            ]
        )
        let env = FixtureSystemEnvironment(
            snapshot: healthyHost, isInteractiveTTY: true, contactsAfterPrompt: .granted
        )
        let emptyRegistry = DomainRegistry()

        let doctorSummary = try DoctorService(environment: env, registry: emptyRegistry)
            .evaluate(executionMode: .permissionHost, view: .summary)
        #expect(doctorSummary.bundledSkills.contains("notes"))
        // The `ml` object arrived after the baseline was taken, so the ceiling is measured without it.
        let mlBytes = try SmithRenderer.makeEncoder().encode(["ml": doctorSummary.mlRuntime]).count - 1
        let doctorBytes = try SmithRenderer.renderSingleton(doctorSummary).stdout.count - mlBytes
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

    @Test("Reminders today summary uses at most 50% of the golden baseline bytes on the same Reminders")
    func remindersTodayMeetsPostCutoverCeiling() throws {
        let data = try Data(contentsOf: Self.fixturesDirectory.appendingPathComponent("reminders-today.json"))
        let fixture = try JSONDecoder().decode(RemindersTodayBaseline.self, from: data)
        let page = SmithPage(
            extras: RemindersOutcomeExtras(window: fixture.meta.window),
            results: fixture.results.map(\.summaryRecord)
        )
        let rendered = try SmithRenderer.renderList(page).stdout
        let response = try #require(try JSONSerialization.jsonObject(with: rendered) as? [String: Any])
        #expect(response["fidelity"] == nil)
        let postBytes = rendered.count
        #expect(
            postBytes * 100 <= Baseline.remindersTodayBytes * 50,
            "Expected reminders today <=50% of \(Baseline.remindersTodayBytes) bytes, got \(postBytes)"
        )
    }
}

private struct RemindersTodayBaseline: Decodable {
    struct Meta: Decodable {
        let window: RemindersWindowBounds
    }

    struct Item: Decodable {
        let id: String
        let title: String
        let listId: String
        let listTitle: String
        let account: String?
        let dueDate: String?
        let allDay: Bool
        let flagged: Bool
        let urgent: Bool
        let notes: String?
        let openSubtaskCount: Int

        var summaryRecord: ReminderRecord {
            let clipped = notes.map { SmithTextTruncation.truncate($0, maxCharacters: 500) }
            return ReminderRecord(
                id: id,
                title: title,
                listId: listId,
                listTitle: listTitle,
                account: account,
                dueDate: dueDate,
                allDay: allDay,
                flagged: flagged,
                urgent: urgent,
                notes: clipped?.text,
                notesTruncated: clipped?.truncated ?? false,
                openSubtaskCount: openSubtaskCount
            )
        }
    }

    let meta: Meta
    let results: [Item]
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
