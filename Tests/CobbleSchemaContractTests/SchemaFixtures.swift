import CobbleCalendar
@testable import CobbleMail
import CobbleMessages
import CobblePhone
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport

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
        String(bytes: try SmithRenderer.renderList(owePage(view: view)).stdout, encoding: .utf8) ?? ""
    }
}

enum SchemaFixtures {
    private static let silentSegments = #""segments":[{"start":0,"end":1,"text":""}]"#

    static func memoRows(view: OutputView) -> String {
        let detail = view == .full ? #","uniqueId":"10000000-0000-4000-8000-000000000001""# : ""
        return """
        {"results":[{"id":"42","title":"Field recording","local":false,"hasEmbeddedTranscript":false\(detail)}]}
        """
    }

    static func memoTranscript(view: OutputView) -> String {
        let detail = view == .full ? "," + silentSegments : ""
        return """
        {"results":[{"id":"42","source":"apple_tsrp","locale":"en_US","text":"","characters":0\(detail)}]}
        """
    }

    static let memoExport = """
    {"results":[{"id":"42","saved":"./field.m4a","bytes":1024,"mimeType":"audio/mp4"}]}
    """

    static func transcribeBatch(view: OutputView) -> String {
        let silentDetail = view == .full ? "," + silentSegments : ""
        let timedWords = #""words":[{"word":"Ready.","start":0.25,"end":0.75}]"#
        let spokenDetail = view == .full ? #","segments":[{"start":0.25,"end":0.75,"text":"Ready."}]"# : ""
        let voicemailLine = #"{"file":"./staged.amr","voicemailId":"A1B2C3D4-E5F6-4789-ABCD-0123456789AB","#
            + #""text":"Ready.","duration":1,"characters":6\#(spokenDetail)}"#
        return """
        {"results":[
        {"file":"./silent.wav","text":"","duration":1,"characters":0,"words":[]\(silentDetail)},
        {"file":"./speech.wav","text":"Ready.","duration":1,"characters":6,\(timedWords)\(spokenDetail)},
        \(voicemailLine),
        {"file":"./field.m4a","saved":["./field.srt"],"duration":10,"characters":64},
        {"file":"./unknown.mkv","error":{"code":"unsupported_media","message":"Unsupported media.","retrySafe":false}}
        ]}
        """
    }

    static let presentMailIndex = MailBodyIndexStatus(
        present: true, storeVersion: "V10", watermarkRowId: 42, pendingCount: 0
    )

    static func callsResponse(view: OutputView) throws -> String {
        let callDate = Date(timeIntervalSince1970: 1_796_572_800)
        let staleDate = Date(timeIntervalSince1970: 1_796_378_400)
        let participant = PhoneParticipant(
            handle: "+14155550101",
            normalizedHandle: view == .full ? "+14155550101" : nil,
            displayName: "Sample Caller"
        )
        let item = CallRecordItem(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            date: callDate,
            duration: 0,
            direction: .missed,
            service: .telephony,
            media: .audio,
            participants: [participant],
            unread: true,
            hasVoicemail: true,
            serviceProvider: view == .full ? "com.apple.Telephony" : nil,
            isoCountryCode: view == .full ? "us" : nil,
            location: view == .full ? "San Francisco, CA" : nil,
            originatingDevice: view == .full ? "iPhone" : nil,
            junkConfidence: view == .full ? 0 : nil,
            blockedByExtension: view == .full ? "CallFilter" : nil,
            disconnectedCause: view == .full ? 14 : nil,
            callTypeRaw: view == .full ? 1 : nil
        )
        let page = SmithPage(
            outcome: SmithOutcome(
                nextCursor: "eyJ2IjoxLCJ0cyI6ODE4MjY1NjAwLjAsInBrIjo0Mn0",
                warnings: [
                    "Local calls store last modified at \(staleDate.ISO8601Format()) (>24h ago); "
                        + "macOS updates this database asynchronously."
                ]
            ),
            extras: PhoneOutcomeExtras(syncedAt: staleDate),
            results: [item]
        )
        return String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8) ?? ""
    }

    static func voicemailResponse(
        view: OutputView,
        includeSnippet: Bool = false,
        includeInlineTranscript: Bool = false
    ) throws -> String {
        let created = Date(timeIntervalSince1970: 1_796_572_800)
        let sender = PhoneParticipant(
            handle: "+14155550101",
            normalizedHandle: view == .full ? "+14155550101" : nil,
            displayName: "Sample Caller"
        )
        let inline = (view == .full && includeInlineTranscript)
            ? VoicemailInlineTranscript(
                text: "Call back and confirm.",
                confidence: 0.94,
                segments: [VoicemailTranscriptSegment(text: "Call back and confirm.", confidence: 0.94)]
            )
            : nil
        let item = VoicemailItem(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            date: created,
            modifiedAt: created,
            duration: 18,
            sender: sender,
            kind: .carrier,
            mailbox: .inbox,
            unread: true,
            hasTranscript: true,
            hasAudio: true,
            transcriptSnippet: includeSnippet ? "Call back and confirm." : nil,
            fileType: view == .full ? "amr" : nil,
            mimeType: view == .full ? "audio/amr" : nil,
            callId: view == .full ? "11111111-2222-4333-8444-555555555555" : nil,
            recipient: view == .full ? "+14155550100" : nil,
            transcriptionStatus: view == .full ? 4 : nil,
            transcriptType: view == .full ? "transcript" : nil,
            transcript: inline
        )
        let extras = PhoneOutcomeExtras(stoppedEarly: includeSnippet)
        let page = SmithPage(extras: extras, results: [item])
        return String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8) ?? ""
    }

    static func voicemailTranscriptResponse(view: OutputView) throws -> String {
        let item = VoicemailTranscriptItem(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            text: "Call back and confirm.",
            characters: 22,
            confidence: 0.94,
            segments: view == .full
                ? [VoicemailTranscriptSegment(text: "Call back and confirm.", confidence: 0.94)]
                : nil,
            segmentsTruncated: view == .full ? true : nil
        )
        let page = SmithPage(extras: PhoneOutcomeExtras(), results: [item])
        return String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8) ?? ""
    }

    static func voicemailExportResponse() throws -> String {
        let receipt = VoicemailExportReceipt(
            id: "A1B2C3D4-E5F6-4789-ABCD-0123456789AB",
            saved: "/tmp/A1B2C3D4-E5F6-4789-ABCD-0123456789AB.amr",
            bytes: 1_024,
            mimeType: "audio/amr",
            fileType: "amr"
        )
        let page = SmithPage(extras: PhoneOutcomeExtras(), results: [receipt])
        return String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8) ?? ""
    }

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
            extra: ["notesAutomation": "on_demand", "reminders": "granted"]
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
