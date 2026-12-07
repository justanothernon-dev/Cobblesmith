import CobbleCalendar
import CobbleContacts
@testable import CobbleMail
import CobbleMessages
import CobblePhone
import CobblePhotos
import CobbleReminders
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

extension SchemaContractTests {
    static let cases: [Case] = [
        Case(schema: ["ml", "status"]) {
            #"{"cachedModels":["embeddinggemma-2-coreml-70fcf18f"],"commit":"dev","#
                + #""traits":["Diarizer"],"version":"0.1.0"}"#
        },
        Case(schema: ["search"]) {
            #"{"warnings":["The Semantic Index was last synced more than 24 hours ago."],"results":["#
                + #"{"account":"work","domain":"mail","id":"V10:42","item":{"account":"work","emailId":"V10:42","#
                + #""subject":"Sample invoice"},"score":0.83},"#
                + #"{"domain":"memos","id":"memo-7","item":{"id":"memo-7","local":true,"title":"Sample recap"},"#
                + #""score":0.41}]}"#
        },
        Case(schema: ["search", "index", "status"]) { #"{"domainCounts":{},"path":"/tmp/semantic-index.sqlite","#
            + #""present":false,"stale":false,"totalVectors":0}"#
        },
        Case(schema: ["search", "index", "sync"]) {
            #"{"domainCounts":{"mail":2,"messages":1},"path":"/tmp/semantic-index.sqlite","present":true,"#
                + #""stale":true,"syncedAt":"2026-12-05T12:00:00Z","totalVectors":3,"#
                + #""vectorSpaceId":"embeddinggemma-2-coreml-rev1:768:0123456789abcdef","#
                + #""warning":"The Semantic Index was last synced more than 24 hours ago."}"#
        },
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
        Case(schema: ["messages", "owe"], view: .summary) { try MessagesFixtures.oweJSON(view: .summary) },
        Case(schema: ["messages", "owe"], view: .full) { try MessagesFixtures.oweJSON(view: .full) },
        Case(schema: ["messages", "unread"]) { try MessagesFixtures.oweJSON(view: .summary) },
        Case(schema: ["messages", "thread"], view: .full) { try MessagesFixtures.oweJSON(view: .full) },
        Case(schema: ["messages", "mark-read"]) {
            let page = SmithPage(
                results: [WriteReceiptItem(
                    conversationId: "iMessage;-;+14155550188", status: "uncertain",
                    retrySafe: false, markedRead: false, warning: "mark_read_unconfirmed"
                )],
                hasBatchPartialFailure: true
            )
            return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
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
            return try #require(String(bytes: try result.render().stdout, encoding: .utf8))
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
            return try #require(String(bytes: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["doctor"], view: .full) {
            let report = try DoctorService(
                environment: FixtureSystemEnvironment(snapshot: SchemaFixtures.doctorSnapshot),
                registry: DomainRegistry()
            ).evaluate(executionMode: .permissionHost, view: .full)
            return try #require(String(bytes: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["authorize"]) {
            let env = FixtureSystemEnvironment(
                snapshot: SchemaFixtures.doctorSnapshot,
                isInteractiveTTY: true,
                contactsAfterPrompt: .granted
            )
            let report = try AuthorizeService(environment: env, registry: DomainRegistry())
                .authorize(executionMode: .permissionHost)
            return try #require(String(bytes: try SmithRenderer.renderSingleton(report).stdout, encoding: .utf8))
        },
        Case(schema: ["stop-host"]) {
            let receipt = PermissionHostStopResult(stopped: true, wasRunning: false, hint: "Already stopped.")
            return try #require(String(bytes: try SmithRenderer.renderSingleton(receipt).stdout, encoding: .utf8))
        },
        Case(schema: ["scope", "create"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "token": .string("cbl_sample_token"),
                "createdAt": .string("2026-12-05T14:00:00Z"),
                "envHint": .string("export COBBLE_SCOPE_TOKEN=cbl_sample_token"),
                "domains": .object(["contacts": .object(["level": .string("r")])])
            ]])
            return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        },
        Case(schema: ["scope", "list"]) {
            let page = SmithPage(results: [[
                "name": JSONValue.string("agent-alpha"),
                "createdAt": .string("2026-12-05T14:00:00Z"),
                "domains": .object(["contacts": .object(["level": .string("r")])])
            ]])
            return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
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
            return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        }
    ] + contactsCases + remindersCases + transcriptionCases + callsCases + voicemailCases
}

extension SchemaContractTests {
    private static var callsCases: [Case] {
        [
            Case(schema: ["calls", "list"], view: .summary) { try SchemaFixtures.callsResponse(view: .summary) },
            Case(schema: ["calls", "list"], view: .full) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["calls", "get"], view: .summary) { try SchemaFixtures.callsResponse(view: .summary) },
            Case(schema: ["calls", "get"], view: .full) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["calls", "get"]) { try SchemaFixtures.callsResponse(view: .full) },
            Case(schema: ["error"]) {
                let err = PhoneErrors.callsStoreNotReady()
                let envelope = SmithErrorEnvelope(error: err.payload.withBuildInfo(version: "0.1.0", commit: "dev"))
                return try #require(String(bytes: try SmithRenderer.renderSingleton(envelope).stdout, encoding: .utf8))
            }
        ]
    }

    private static var voicemailCases: [Case] {
        [
            Case(schema: ["voicemail", "list"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary)
            },
            Case(schema: ["voicemail", "list"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full)
            },
            Case(schema: ["voicemail", "search"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary, includeSnippet: true)
            },
            Case(schema: ["voicemail", "search"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full, includeSnippet: true)
            },
            Case(schema: ["voicemail", "get"], view: .summary) {
                try SchemaFixtures.voicemailResponse(view: .summary)
            },
            Case(schema: ["voicemail", "get"], view: .full) {
                try SchemaFixtures.voicemailResponse(view: .full, includeInlineTranscript: true)
            },
            Case(schema: ["voicemail", "get"]) {
                try SchemaFixtures.voicemailResponse(view: .full, includeInlineTranscript: true)
            },
            Case(schema: ["voicemail", "transcript"], view: .summary) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .summary)
            },
            Case(schema: ["voicemail", "transcript"], view: .full) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .full)
            },
            Case(schema: ["voicemail", "transcript"]) {
                try SchemaFixtures.voicemailTranscriptResponse(view: .full)
            }
        ]
    }

    private static var transcriptionCases: [Case] {
        OutputView.allCases.flatMap { view in
            [
                Case(schema: ["memos", "list"], view: view) { SchemaFixtures.memoRows(view: view) },
                Case(schema: ["memos", "search"], view: view) { SchemaFixtures.memoRows(view: view) },
                Case(schema: ["memos", "transcript"], view: view) { SchemaFixtures.memoTranscript(view: view) },
                Case(schema: ["memos", "export"], view: view) { SchemaFixtures.memoExport },
                Case(schema: ["transcribe"], view: view) { SchemaFixtures.transcribeBatch(view: view) }
            ]
        } + [
            Case(schema: ["memos", "transcript"]) { SchemaFixtures.memoTranscript(view: .full) },
            Case(schema: ["transcribe"]) { SchemaFixtures.transcribeBatch(view: .summary) }
        ]
    }

    private static var remindersCases: [Case] {
        [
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
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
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
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            },
            Case(schema: ["reminders", "lists"]) {
                let page = SmithPage(
                    extras: RemindersOutcomeExtras(),
                    results: [ReminderListRecord(
                        id: "L-1", title: "Studio Ops", account: "iCloud", pinned: true, openCount: 3, completedCount: 1
                    )]
                )
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            },
            Case(schema: ["reminders", "smart-lists"], view: .summary) {
                let page = SmithPage(
                    extras: RemindersOutcomeExtras(),
                    results: [ReminderSmartListRecord(
                        id: "SL-1", title: "Today", kind: "built_in", smartListType: "today", pinned: true
                    )]
                )
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            },
            Case(schema: ["reminders", "smart-lists"], view: .full) {
                let page = SmithPage(
                    extras: RemindersOutcomeExtras(),
                    results: [ReminderSmartListRecord(
                        id: "SL-1", title: "Launch Radar", kind: "custom", smartListType: "custom",
                        filterEncoding: "json", filterSummary: "tag: launch"
                    )]
                )
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            },
            Case(schema: ["reminders", "templates"], view: .summary) {
                let page = SmithPage(
                    extras: RemindersOutcomeExtras(),
                    results: [ReminderTemplateRecord(id: "T-1", title: "Release", sectionCount: 2, itemCount: 4)]
                )
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            },
            Case(schema: ["reminders", "templates"], view: .full) {
                let page = SmithPage(
                    extras: RemindersOutcomeExtras(),
                    results: [ReminderTemplateRecord(
                        id: "T-1", title: "Release", sectionCount: 1, itemCount: 1,
                        sections: [ReminderSectionSummary(id: "S-1", title: "Prep")], itemTitles: ["Cut tag"]
                    )]
                )
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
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
                return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
            }
        ]
    }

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
                    try #require(String(bytes: try page.renderOutcomePage().stdout, encoding: .utf8))
                }
            }
        }
    }
}
