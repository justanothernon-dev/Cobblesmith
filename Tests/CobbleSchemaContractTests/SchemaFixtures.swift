import CobbleCalendar
@testable import CobbleMail
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport

enum SchemaFixtures {
    static let presentMailIndex = MailBodyIndexStatus(
        present: true, storeVersion: "V10", watermarkRowId: 42, pendingCount: 0
    )

    static func mailIndexResponse(_ status: MailBodyIndexStatus) throws -> String {
        String(bytes: try SmithRenderer.renderSingleton(status).stdout, encoding: .utf8) ?? ""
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
        return String(bytes: try result.render().stdout, encoding: .utf8) ?? ""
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
