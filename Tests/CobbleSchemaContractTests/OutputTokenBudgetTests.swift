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

    @Test("Reminders today meets >=50% post-cutover UTF-8 byte reduction ceiling")
    func remindersTodayMeetsPostCutoverCeiling() throws {
        let longNote = String(repeating: "Confirm shipping address and attach invoice copy. ", count: 14)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let preBytes = try encoder.encode(Self.preCutoverRemindersToday(longNote: longNote)).count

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

    private static func preCutoverRemindersToday(longNote: String) -> JSONValue {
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
