import CobbleCalendar
@testable import CobbleMail
@testable import CobbleMessages
@testable import CobblePhotos
import CobbleReminders
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Reviewer and Verifier Regression Checks (S-05, S-10, S-12, S-13, S-14, S-15)")
struct ReviewerVerifierFixesAcceptanceTests {
    @Test("Doctor summary omits Reminders ObjC selector probes and empty arrays while full view includes probes")
    func doctorSummaryOmitsRemindersProbesAndEmptyArrays() async throws {
        let probes = (1...40).map { idx in
            RemindersSelectorProbe(
                capability: "subtasks",
                className: "REMReminderChangeItem",
                selectorName: "probeSelector\(idx):",
                available: true
            )
        }
        let health = RemindersRuntimeHealth(
            frameworkLoaded: true,
            frameworkPath: "/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit",
            capabilities: ["sections", "subtasks"],
            probes: probes
        )
        let messagesEmptyOrphans = DomainDescriptor(
            id: "messages",
            inspectDiagnostics: { _, _ in
                [DomainDoctorDiagnostic(key: "orphanedMessagesPids", payload: Data("[]".utf8))]
            }
        )
        let registry = DomainRegistry(descriptors: [
            CobbleRemindersDomain.makeDescriptor(healthProvider: { health }),
            messagesEmptyOrphans
        ])
        let env = FixtureSystemEnvironment(snapshot: SchemaFixtures.doctorSnapshot)

        let summaryData = try SmithRenderer.renderSingleton(
            DoctorService(environment: env, registry: registry).evaluate(executionMode: .permissionHost, view: .summary)
        ).stdout
        let summaryObj = try #require(try JSONSerialization.jsonObject(with: summaryData) as? [String: Any])
        #expect(summaryObj["orphanedMessagesPids"] == nil)
        let summaryHealth = try #require(summaryObj["remindersRuntimeHealth"] as? [String: Any])
        #expect(summaryHealth["probes"] == nil && summaryHealth["frameworkPath"] == nil)
        #expect(summaryHealth["missingRequired"] == nil && summaryHealth["missingOptional"] == nil)
        #expect(summaryHealth["frameworkLoaded"] as? Bool == true)
        #expect(try await JSONSchemaChecker.violations(
            response: String(bytes: summaryData, encoding: .utf8) ?? "", command: ["doctor"], view: .summary
        ).isEmpty)

        let fullData = try SmithRenderer.renderSingleton(
            DoctorService(environment: env, registry: registry).evaluate(executionMode: .permissionHost, view: .full)
        ).stdout
        let fullObj = try #require(try JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        #expect((fullObj["orphanedMessagesPids"] as? [Int])?.isEmpty == true)
        let fullHealth = try #require(fullObj["remindersRuntimeHealth"] as? [String: Any])
        #expect((fullHealth["probes"] as? [[String: Any]])?.count == 40)
        Self.expectNoRetiredRemindersHealth(summaryHealth, fullHealth)
        #expect(fullHealth["frameworkPath"] != nil && summaryData.count * 2 < fullData.count)
        #expect(try await JSONSchemaChecker.violations(
            response: String(bytes: fullData, encoding: .utf8) ?? "", command: ["doctor"], view: .full
        ).isEmpty)
    }

    private static func expectNoRetiredRemindersHealth(_ healthReports: [String: Any]...) {
        for health in healthReports {
            #expect(health["remStoreInstantiated"] == nil && health["saveCalled"] == nil)
        }
    }

    @Test("Messages owe and who normalize empty Beeper chat titles ('') to nil on untitled chats")
    func messagesEmptyStringTitleNormalizedToNil() async throws {
        let engine = EmptyTitleMessagesEngine()
        let resolver = ContactResolver(store: FixtureContactStore(status: .granted))
        let service = MessagesReadService(engine: engine, contactResolver: resolver)

        let oweRendered = try SmithRenderer.renderList(await service.owe(MessagesReadOptions(view: .summary)))
        let oweRoot = try #require(try JSONSerialization.jsonObject(with: oweRendered.stdout) as? [String: Any])
        let oweItems = try #require(oweRoot["results"] as? [[String: Any]])
        let groupItem = try #require(oweItems.first { $0["type"] as? String == "group" })
        let singleItem = try #require(oweItems.first { $0["type"] as? String == "single" })
        #expect(groupItem["title"] == nil)
        #expect((groupItem["label"] as? String)?.isEmpty == false)
        #expect(singleItem["title"] == nil)

        let whoRendered = try SmithRenderer.renderList(await service.who(query: "+14155550191", view: .summary))
        let whoRoot = try #require(try JSONSerialization.jsonObject(with: whoRendered.stdout) as? [String: Any])
        let whoItems = try #require(whoRoot["results"] as? [[String: Any]])
        #expect(whoItems.allSatisfy { $0["title"] == nil })
    }

    @Test("Photos detail, people, and Photos/Calendar write receipts omit false flags and empty arrays")
    func photosAndCalendarModelsOmitFalseAndEmptyArrays() async throws {
        let detailSummary = PhotosSchemaFixtures.detail(
            id: "ASSET-1", filename: "IMG_0001.JPG", uti: "public.jpeg",
            keywords: ["beach"], rating: 4, location: PhotoCoordinate(latitude: 37.7, longitude: -122.4),
            view: .summary
        )
        let detailSummaryJSON = try Self.renderPhotos([detailSummary])
        let item = try Self.firstResult(of: detailSummaryJSON)
        #expect(item["uti"] == nil && item["keywords"] == nil && item["rating"] == nil && item["location"] == nil)
        #expect(item["isFavorite"] == nil && item["isHidden"] == nil && item["isEdited"] == nil)
        #expect(item["albums"] == nil && item["persons"] == nil && item["resources"] == nil)
        #expect(try await JSONSchemaChecker.violations(
            response: detailSummaryJSON, command: ["photos", "get"], view: .summary
        ).isEmpty)

        let person = PhotosSchemaFixtures.person(id: "P-1", displayName: "Unknown", assetCount: 3, isNamed: false)
        let personJSON = try Self.renderPhotos([person])
        let personObj = try Self.firstResult(of: personJSON)
        #expect(personObj["isFavorite"] == nil && personObj["isNamed"] as? Bool == false)
        #expect(try await JSONSchemaChecker.violations(response: personJSON, command: ["photos", "people"]).isEmpty)

        let albumJSON = try Self.renderPhotos([PhotoAlbumWriteReceipt(
            action: "create", id: "ALB-1", title: "Summer", addedIds: [], alreadyPresentIds: [], removedIds: [],
            notPresentIds: []
        )])
        let albumObj = try Self.firstResult(of: albumJSON)
        #expect(albumObj["dryRun"] == nil && albumObj["addedIds"] == nil && albumObj["removedIds"] == nil)
        #expect(try await JSONSchemaChecker.violations(
            response: albumJSON, command: ["photos", "album.create"]
        ).isEmpty)

        let calReceipt = CalendarWriteReceipt(
            action: "delete", deleted: true, calendar: "Work", calendarId: "C-1", source: "iCloud"
        )
        let calPage = SmithPage(extras: CalendarOutcomeExtras(), results: [calReceipt])
        let calJSON = String(bytes: try SmithRenderer.renderList(calPage).stdout, encoding: .utf8) ?? ""
        let calObj = try Self.firstResult(of: calJSON)
        #expect(calObj["dryRun"] == nil && calObj["changes"] == nil && calObj["existingAttendees"] == nil)
        #expect(try await JSONSchemaChecker.violations(response: calJSON, command: ["calendar", "delete"]).isEmpty)
    }

    @Test("Photos lookup/write schemas, Calendar get summary schema, and Mail attachment save schema validate")
    func photosLookupWriteCalendarSummaryAndMailSaveSchemasValidate() async throws {
        let fullDetail = PhotosSchemaFixtures.detail(
            id: "ASSET-2", filename: "IMG_0002.HEIC", uti: "public.heic",
            keywords: ["coast"], rating: 5, isFavorite: true,
            location: PhotoCoordinate(latitude: 37.8, longitude: -122.5), view: .full
        )
        let fullDetailJSON = try Self.renderPhotos([fullDetail])
        #expect(try await JSONSchemaChecker.violations(
            response: fullDetailJSON, command: ["photos", "get"], view: .full
        ).isEmpty)
        #expect(!(try await JSONSchemaChecker.violations(
            response: fullDetailJSON, command: ["photos", "get"], view: .summary
        )).isEmpty)

        let exportJSON = try Self.renderPhotos([PhotoExportReceipt(
            id: "ASSET-2", variant: .current,
            files: [PhotoExportedFile(role: "primary", path: "/tmp/out.jpg", byteCount: 128, sha256: "deadbeef")]
        )])
        #expect(try Set(Self.firstResult(of: exportJSON).keys) == ["id", "variant", "files"])
        #expect(try await JSONSchemaChecker.violations(response: exportJSON, command: ["photos", "export"]).isEmpty)

        let importJSON = try Self.renderPhotos([PhotoImportReceipt(
            status: .imported, unitKind: "single", sourcePaths: ["/tmp/in.jpg"], id: "ASSET-3", albumId: nil,
            duplicateOf: nil, matchKind: nil
        )])
        #expect(try Self.firstResult(of: importJSON)["dryRun"] == nil)
        #expect(!importJSON.contains("previewed"))
        #expect(try await JSONSchemaChecker.violations(response: importJSON, command: ["photos", "import"]).isEmpty)

        let editJSON = try Self.renderPhotos([PhotoEditReceipt(
            id: "ASSET-2", changedFields: ["isFavorite"],
            before: PhotosSchemaFixtures.snapshot(isFavorite: false),
            after: PhotosSchemaFixtures.snapshot(isFavorite: true)
        )])
        #expect(try await JSONSchemaChecker.violations(response: editJSON, command: ["photos", "edit"]).isEmpty)

        let calService = SchemaFixtures.calendarService()
        let eventID = try #require(try calService.today().results.first?.id)
        let calSummaryGet = try SchemaContractTests.rendered(calService.get(id: eventID, view: .summary))
        let calSummaryItem = try Self.firstResult(of: calSummaryGet)
        #expect(calSummaryItem["calendarId"] == nil && calSummaryItem["availability"] == nil)
        #expect(try await JSONSchemaChecker.violations(
            response: calSummaryGet, command: ["calendar", "get"], view: .summary
        ).isEmpty)
    }

    @Test("Photos people detectionKind enum and empty-string sentinels across Mail, Reminders, Watch, and Photos")
    func roundTwoSchemaEnumAndEmptyStringSentinelOmission() async throws {
        // 1. Photos people schema accepts dog/cat/unknown detectionKind & omits empty fullName
        let peopleJSON = try Self.renderPhotos([
            PhotosSchemaFixtures.person(
                id: "P-DOG", displayName: "Biscuit", fullName: "", detectionKind: .dog, assetCount: 9
            ),
            PhotosSchemaFixtures.person(id: "P-CAT", displayName: "Mochi", detectionKind: .cat, assetCount: 4),
            PhotosSchemaFixtures.person(
                id: "P-UNK", displayName: "Cluster 3", detectionKind: .unknown, assetCount: 2, isNamed: false
            )
        ])
        let firstPerson = try Self.firstResult(of: peopleJSON)
        #expect(firstPerson["fullName"] == nil)
        #expect(try await JSONSchemaChecker.violations(response: peopleJSON, command: ["photos", "people"]).isEmpty)

        // 2. Mail unnamed sender, empty subject, and empty summary omit ""
        var mailItem = MailEmailItem(
            rowID: 1, accountID: "A1", mailboxPath: "INBOX", account: "Personal", emailId: "V10:1",
            subject: "", summary: "", dateReceived: nil, unread: true, flagged: nil,
            sender: MailParticipant(handle: "archive@example.test", displayName: "")
        )
        mailItem.selectSummary()
        let mailPage = MailReadResult.emails(SmithPage(extras: MailOutcomeExtras(), results: [mailItem]))
        let mailData = try mailPage.render().stdout
        let mailObj = try Self.firstResult(of: String(bytes: mailData, encoding: .utf8) ?? "")
        let senderObj = try #require(mailObj["sender"] as? [String: Any])
        #expect(senderObj["name"] == nil && mailObj["subject"] == nil && mailObj["summary"] == nil)

        // 3. Reminders assignment and section omit empty-string names/titles
        let reminder = ReminderRecord(
            id: "REM-1", title: "Review PR", listId: "L-1", listTitle: "Work",
            section: ReminderSectionSummary(id: "SEC-1", title: ""),
            assignment: ReminderAssignmentRecord(assigneeId: "SH-1", assigneeName: "")
        )
        let remData = try SmithRenderer.makeEncoder().encode(reminder)
        let remObj = try #require(try JSONSerialization.jsonObject(with: remData) as? [String: Any])
        let assignObj = try #require(remObj["assignment"] as? [String: Any])
        let secObj = try #require(remObj["section"] as? [String: Any])
        #expect(assignObj["assigneeName"] == nil && secObj["title"] == nil)

        // 4. Messages watch conversationUpdate normalizes empty patch title ("") to nil
        let watchEvent = LiveBeeperMessagesWatchEngine.conversationUpdate(
            id: "iMessage;+;chat8888", patch: ["title": "", "isPinned": true]
        )
        if case let .conversationUpdated(_, _, _, pinned, title) = watchEvent {
            #expect(pinned == true && title == nil)
        } else {
            Issue.record("Expected .conversationUpdated watch event")
        }

        // 5. Photos get omits empty originalFilename, title, caption, and timezoneName
        let detailJSON = try Self.renderPhotos([PhotosSchemaFixtures.detail(
            id: "ASSET-EMPTY", filename: "IMG_0099.HEIC", originalFilename: "",
            timezoneName: "", title: "", caption: "", view: .summary
        )])
        let detailObj = try Self.firstResult(of: detailJSON)
        #expect(detailObj["originalFilename"] == nil && detailObj["title"] == nil)
        #expect(detailObj["caption"] == nil && detailObj["timezoneName"] == nil)
    }

    private static func renderPhotos<T: Encodable & Sendable>(_ items: [T]) throws -> String {
        let data = try SmithRenderer.renderList(SmithPage(extras: PhotosOutcomeExtras(), results: items)).stdout
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    private static func firstResult(of json: String) throws -> [String: Any] {
        let root = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        return try #require((root["results"] as? [[String: Any]])?.first)
    }
}

private final class EmptyTitleMessagesEngine: MessagesReadEngine, @unchecked Sendable {
    private let groupChat = EngineConversationSnapshot(
        id: "iMessage;+;chat8888", rowId: 1, type: "group", title: "",
        timestamp: Date(timeIntervalSince1970: 1_796_457_600), isUnread: true, unreadCount: 1,
        participants: [
            EngineParticipantSnapshot(handle: "+14155550190", isSelf: true),
            EngineParticipantSnapshot(handle: "+14155550191", isSelf: false),
            EngineParticipantSnapshot(handle: "+14155550192", isSelf: false)
        ]
    )
    private let singleChat = EngineConversationSnapshot(
        id: "iMessage;-;+14155550191", rowId: 2, type: "single", title: "",
        timestamp: Date(timeIntervalSince1970: 1_796_457_500), isUnread: true, unreadCount: 1,
        participants: [
            EngineParticipantSnapshot(handle: "+14155550190", isSelf: true),
            EngineParticipantSnapshot(handle: "+14155550191", isSelf: false)
        ]
    )

    func listConversations() async throws -> [EngineConversationSnapshot] { [groupChat, singleChat] }

    func listMessages(conversationId: String) async throws -> [EngineMessageSnapshot] {
        [EngineMessageSnapshot(
            id: "msg-\(conversationId)", rowId: 10, threadId: conversationId,
            timestamp: Date(timeIntervalSince1970: 1_796_457_600),
            senderHandle: "+14155550191", isFromMe: false, text: "Ping"
        )]
    }

    func resolveAttachmentPath(attachmentId: String, srcURL: String?) throws -> AttachmentPathResolution {
        AttachmentPathResolution(path: srcURL, loading: false)
    }
}
