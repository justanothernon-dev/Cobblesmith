import Foundation
import GrannyCore
import GrannyMessages
import SQLite3
import Testing

@Suite("Messages Thread, Search, and Who Acceptance")
struct MessagesExtendedReadsAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    @Test("thread resolves by name/handle/GUID, supports --lines 1, --from, --all, empty window, and exit 3/10")
    func threadResolutionFiltersAndErrorExits() async throws {
        let now = Self.fixedNow
        let service = ExtendedReadsFixtures.makeThreadService(now: now, contactsStatus: .granted)

        let byName = try await service.thread(MessagesThreadOptions(target: "Alex Rivera"))
        #expect(byName.exitCode == .success)
        #expect(byName.results.count == 1)
        #expect(byName.results[0].turns.count == 2)

        let oneLine = try await service.thread(MessagesThreadOptions(target: "+14155550701", lines: 1))
        let totalMessages = oneLine.results[0].turns.reduce(0) { $0 + $1.messages.count }
        #expect(totalMessages == 1)

        let fromMe = try await service.thread(MessagesThreadOptions(target: "+14155550701", all: true, from: "me"))
        let allFromMe = fromMe.results[0].turns.allSatisfy { $0.sender == "+14155550199" }
        #expect(allFromMe)

        let emptyWin = try await service.thread(
            MessagesThreadOptions(target: "iMessage;-;+14155550702", contextSince: "1h")
        )
        #expect(emptyWin.results[0].windowEmpty == true)
        #expect(emptyWin.results[0].turns.isEmpty == true)

        do {
            _ = try await service.thread(MessagesThreadOptions(target: "+14155559999"))
            Issue.record("Expected notFound error for missing conversation")
        } catch let error as GrannyError {
            #expect(error.exitCode == .notFound)
        }

        do {
            _ = try await service.thread(MessagesThreadOptions(target: "Jordan"))
            Issue.record("Expected ambiguousTarget error for ambiguous name")
        } catch let error as GrannyError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect((error.candidates?.count ?? 0) >= 2)
        }
    }

    @Test("search runs case-insensitive newest-first with filters, tie-safe pagination, and degraded Contacts")
    func searchFiltersPaginationAndDegradedContacts() async throws {
        let now = Self.fixedNow
        let service = ExtendedReadsFixtures.makeSearchService(now: now, contactsStatus: .denied)

        let page1 = try await service.search(MessagesSearchOptions(query: "invoice", limit: 2))
        #expect(page1.exitCode == .success)
        #expect(page1.meta.query == "invoice")
        #expect(page1.meta.contactsAccess == "denied")
        #expect(page1.results.count == 2)
        #expect(page1.meta.nextCursor != nil)

        let page2 = try await service.search(
            MessagesSearchOptions(query: "invoice", limit: 2, cursor: page1.meta.nextCursor)
        )
        let allIDs = page1.results.map(\.message.id) + page2.results.map(\.message.id)
        #expect(allIDs.count == 3)
        #expect(Set(allIDs).count == 3)

        let mediaOnly = try await service.search(MessagesSearchOptions(query: "invoice", mediaOnly: true))
        #expect(mediaOnly.results.count == 1)
        #expect(!mediaOnly.results[0].message.attachments.isEmpty)

        let scoped = try await service.search(
            MessagesSearchOptions(query: "invoice", inTarget: "iMessage;-;+14155550701", from: "others")
        )
        #expect(scoped.results.allSatisfy { $0.conversationId == "iMessage;-;+14155550701" })
    }

    @Test("who resolves full chat.db history beyond 25 chats, exits 10 on ambiguity and 4 on denied Contacts")
    func whoFullHistoryAmbiguityAndPermissionGate() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-who-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("chat.db")
        try ExtendedReadsFixtures.createSyntheticFullHistoryDB(at: dbURL, chatCount: 30)
        let sqlStore = SQLiteChatStore(databaseURL: dbURL)

        let guids = try sqlStore.conversationGuids(matchingHandles: ["+14155550801"])
        #expect(guids.count == 30)

        let service = ExtendedReadsFixtures.makeWhoService(sqlStore: sqlStore, contactsStatus: .granted)
        let found = try await service.who(query: "Casey Morgan")
        #expect(found.exitCode == .success)
        #expect(found.results.count == 30)

        do {
            _ = try await service.who(query: "Jordan")
            Issue.record("Expected exit 10 on ambiguous who query")
        } catch let error as GrannyError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.code == "ambiguous_target")
            #expect((error.candidates?.count ?? 0) >= 2)
        }

        let deniedService = ExtendedReadsFixtures.makeWhoService(sqlStore: sqlStore, contactsStatus: .denied)
        do {
            _ = try await deniedService.who(query: "Casey Morgan")
            Issue.record("Expected exit 4 when Contacts access is denied")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.missingPermission == "contacts")
        }
    }

    @Test("granny messages CLI exposes thread, search, and who with expected flags")
    func cliExposesThreadSearchAndWho() throws {
        let binaryURL = try ExtendedReadsFixtures.locateGrannyExecutable()
        let help = try ExtendedReadsFixtures.runCLI(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("thread"))
        #expect(help.stdout.contains("search"))
        #expect(help.stdout.contains("who"))

        let searchHelp = try ExtendedReadsFixtures.runCLI(
            executable: binaryURL,
            arguments: ["messages", "search", "--help"]
        )
        #expect(searchHelp.exitCode == 0)
        #expect(searchHelp.stdout.contains("--media-only"))
        #expect(searchHelp.stdout.contains("--in"))
        #expect(!searchHelp.stdout.contains("--json"))
    }
}

private enum ExtendedReadsFixtures {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func sampleContacts() -> [ContactCard] {
        [
            ContactCard(id: "c-alex", displayName: "Alex Rivera", phoneHandles: ["+14155550701"]),
            ContactCard(id: "c-casey", displayName: "Casey Morgan", phoneHandles: ["+14155550801"]),
            ContactCard(id: "c-j1", displayName: "Jordan Lee", phoneHandles: ["+14155550711"]),
            ContactCard(id: "c-j2", displayName: "Jordan Park", phoneHandles: ["+14155550712"])
        ]
    }

    static func makeThreadService(now: Date, contactsStatus: ContactsAccessStatus) -> MessagesExtendedReadService {
        let chat1 = "iMessage;-;+14155550701"
        let chat2 = "iMessage;-;+14155550702"
        let convs = [
            EngineConversationSnapshot(
                id: chat1, rowId: 1, timestamp: now,
                participants: [
                    EngineParticipantSnapshot(handle: "+14155550701"),
                    EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
                ]
            ),
            EngineConversationSnapshot(
                id: chat2, rowId: 2, timestamp: now.addingTimeInterval(-86_400 * 10),
                participants: [EngineParticipantSnapshot(handle: "+14155550702")]
            )
        ]
        let msgs: [String: [EngineMessageSnapshot]] = [
            chat1: [
                EngineMessageSnapshot(
                    id: "t-1", rowId: 10, threadId: chat1, timestamp: now.addingTimeInterval(-300),
                    senderHandle: "+14155550199", isFromMe: true, text: "First turn"
                ),
                EngineMessageSnapshot(
                    id: "t-2", rowId: 11, threadId: chat1, timestamp: now.addingTimeInterval(-120),
                    senderHandle: "+14155550701", isFromMe: false, text: "Reply turn"
                ),
                EngineMessageSnapshot(
                    id: "t-3", rowId: 12, threadId: chat1, timestamp: now,
                    senderHandle: "+14155550199", isFromMe: true, text: "Latest self message"
                )
            ],
            chat2: [
                EngineMessageSnapshot(
                    id: "old-1", rowId: 20, threadId: chat2, timestamp: now.addingTimeInterval(-86_400 * 10),
                    senderHandle: "+14155550702", isFromMe: false, text: "Old message"
                )
            ]
        ]
        let engine = FixtureMessagesReadEngine(conversations: convs, messagesByConversation: msgs)
        let resolver = ContactResolver(store: FixtureContactStore(status: contactsStatus, cards: sampleContacts()))
        return MessagesExtendedReadService(engine: engine, contactResolver: resolver, now: { now })
    }

    static func makeSearchService(now: Date, contactsStatus: ContactsAccessStatus) -> MessagesExtendedReadService {
        let chat1 = "iMessage;-;+14155550701"
        let chat2 = "iMessage;-;+14155550702"
        let convs = [
            EngineConversationSnapshot(
                id: chat1, rowId: 1, timestamp: now,
                participants: [
                    EngineParticipantSnapshot(handle: "+14155550701"),
                    EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
                ]
            ),
            EngineConversationSnapshot(
                id: chat2, rowId: 2, timestamp: now,
                participants: [EngineParticipantSnapshot(handle: "+14155550702")]
            )
        ]
        let hitA = EngineMessageSnapshot(
            id: "hit-1", rowId: 101, threadId: chat1, timestamp: now,
            senderHandle: "+14155550701", isFromMe: false, text: "INVOICE attached",
            attachments: [EngineAttachmentSnapshot(id: "a1", type: "img", srcURL: "file:///tmp/inv.png")]
        )
        let hitB = EngineMessageSnapshot(
            id: "hit-2", rowId: 102, threadId: chat1, timestamp: now,
            senderHandle: "+14155550199", isFromMe: true, text: "Got the invoice"
        )
        let hitC = EngineMessageSnapshot(
            id: "hit-3", rowId: 103, threadId: chat2, timestamp: now.addingTimeInterval(-3600),
            senderHandle: "+14155550702", isFromMe: false, text: "Old invoice reminder"
        )
        let engine = FixtureMessagesReadEngine(
            conversations: convs,
            messagesByConversation: [chat1: [hitA, hitB], chat2: [hitC]],
            attachmentResolutions: ["a1": AttachmentPathResolution(path: "/tmp/inv.png", loading: false)]
        )
        let store = FixtureMessagesExtendedReadStore(indexedMessages: [hitA, hitB, hitC])
        let resolver = ContactResolver(store: FixtureContactStore(status: contactsStatus, cards: sampleContacts()))
        return MessagesExtendedReadService(engine: engine, indexStore: store, contactResolver: resolver, now: { now })
    }

    static func makeWhoService(
        sqlStore: SQLiteChatStore,
        contactsStatus: ContactsAccessStatus
    ) -> MessagesExtendedReadService {
        let convs: [EngineConversationSnapshot] = (1...30).map { (idx: Int) -> EngineConversationSnapshot in
            let conversationType = idx == 1 ? "single" : "group"
            let title: String? = idx == 1 ? nil : "Team \(idx)"
            return EngineConversationSnapshot(
                id: "iMessage;-;group-casey-\(idx)",
                rowId: Int64(idx),
                type: conversationType,
                title: title,
                participants: [EngineParticipantSnapshot(handle: "+14155550801")]
            )
        }
        let engine = FixtureMessagesReadEngine(conversations: convs)
        let resolver = ContactResolver(store: FixtureContactStore(status: contactsStatus, cards: sampleContacts()))
        return MessagesExtendedReadService(engine: engine, indexStore: sqlStore, contactResolver: resolver)
    }

    static func createSyntheticFullHistoryDB(at url: URL, chatCount: Int) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            throw GrannyError(code: "sqlite_setup", message: "Could not open synthetic DB.")
        }
        defer { sqlite3_close(handle) }
        var sql = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, handle_id INTEGER,
          is_from_me INTEGER, date INTEGER, cache_has_attachments INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO handle (ROWID, id) VALUES (1, '+14155550801');
        """
        for idx in 1...chatCount {
            sql += "INSERT INTO chat (ROWID, guid) VALUES (\(idx), 'iMessage;-;group-casey-\(idx)');\n"
            sql += "INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (\(idx), 1);\n"
        }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw GrannyError(code: "sqlite_setup", message: "Could not populate synthetic DB.")
        }
    }

    static func locateGrannyExecutable() throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func runCLI(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, out)
    }
}
