import CobbleCalendar
import CobbleContacts
@testable import CobbleMail
@testable import CobbleMaps
import CobbleMessages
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
        Case(schema: ["mail", "search"], view: .summary) { try SchemaFixtures.mailResponse(view: .summary) },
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
            return try PhotosSchemaFixtures.render([PhotosSchemaFixtures.group(assets, view: .full)], reclaimable: 42)
        },
        Case(schema: ["scope", "revoke"]) {
            let page = SmithPage(results: [["name": JSONValue.string("agent-alpha"), "revoked": .bool(true)]])
            return try #require(String(bytes: try SmithRenderer.renderList(page).stdout, encoding: .utf8))
        }
    ] + contactsCases + remindersCases + transcriptionCases + notesReadCases + notesWriteCases + notesRichCases
        + mapsCases + callsCases + voicemailCases
}

extension SchemaContractTests {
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
                        earlyReminders: [.init(unit: "hour", value: 1, label: "1 hour before")],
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

extension SchemaContractTests {
    private static var mapsCases: [Case] {
        let coordinate = MapCoordinate(lat: 42, lon: -72)
        let endpoint = MapResolvedEndpoint(id: "sample-id", name: "Sample Cafe", coordinate: coordinate)
        func place(full: Bool) -> MapPlace {
            MapPlace(id: endpoint.id, name: endpoint.name, coordinate: coordinate, shortAddress: "12 Sample Street",
                     cityWithContext: "Example City", category: "cafe", distanceMeters: 50,
                     fullAddress: full ? "12 Sample Street, Example City" : nil, cityName: full ? "Example City" : nil,
                     regionName: nil, regionCode: nil, phone: nil, url: nil, timeZone: nil,
                     alternateIds: full ? ["alternate"] : nil)
        }
        func image(snapshot: Bool) -> MapImageReceipt {
            MapImageReceipt(path: "/tmp/map", format: snapshot ? .jpeg : .png, widthPx: 800, heightPx: 600, bytes: 9200,
                            center: coordinate, spanMeters: snapshot ? 800 : nil, style: snapshot ? .standard : nil)
        }
        let step = MapRouteStep(instruction: "Turn left", distanceMeters: 20, notice: nil, transportType: "walk")
        let route = MapDirectionsResult(mode: .walk, origin: endpoint, destination: endpoint, name: "Sample route",
                                        distanceMeters: 200, expectedTravelSeconds: 180, advisoryNotices: nil,
                                        steps: [step])
        let eta = MapETA(mode: .transit, origin: endpoint, destination: endpoint, distanceMeters: 200,
                         expectedTravelSeconds: 180, expectedDepartureDate: Date(timeIntervalSince1970: 0),
                         expectedArrivalDate: Date(timeIntervalSince1970: 180))
        func fixture<Item: Encodable & Sendable>(_ verb: String, _ item: Item, view: OutputView? = nil) -> Case {
            Case(schema: ["maps", verb], view: view) {
                try #require(String(bytes: try SmithPage(results: [item]).renderOutcomePage().stdout, encoding: .utf8))
            }
        }
        let arrivals = #"{"cacheAgeSeconds":4,"feedTimestamp":"2026-12-07T17:30:12Z","results":[{"arrivalTime":"#
            + #""2026-12-07T17:33:00Z","assignedTrack":"7","direction":"inbound","minutesAway":3,"routeId":"1","#
            + #""stopId":"102","stopName":"Sample Station","trainStatus":"On-Time","tripId":"sample-trip"}]}"#
        let alerts = #"{"feedTimestamp":"2026-12-07T17:30:12Z","results":[{"activePeriods":[{"start":"#
            + #""2026-12-07T17:00:00Z"}],"description":"Sample detail","descriptionTruncated":true,"#
            + #""effect":"detour","header":"Sample header","id":"sample:1","lines":["A"]}]}"#
        let trip = #"{"provider":"google_routes_v2","results":[{"departureTime":"2026-12-07T17:32:00Z","#
            + #""destination":{"coordinate":{"lat":42,"lon":-72}},"distanceMeters":900,"durationSeconds":300,"#
            + #""legs":[{"line":"A","mode":"subway","stopCount":2}],"origin":{"coordinate":{"lat":42,"lon":-72}}}]}"#
        return [
            Case(schema: ["maps", "mta", "arrivals"], view: .full) { arrivals },
            Case(schema: ["maps", "mta", "alerts"], view: .full) { alerts }, Case(schema: ["maps", "transit"]) { trip },
            fixture("search", place(full: false)), fixture("place", place(full: true)),
            fixture("geocode", place(full: false)), fixture("reverse", place(full: false)),
            fixture("directions", route, view: .full), fixture("eta", eta),
            fixture("snapshot", image(snapshot: true)), fixture("look-around", image(snapshot: false))
        ]
    }
}
