import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SQLite3
import Testing

struct MessagesExtendedReadsUnitTests {
    @Test func sqliteFiltersMixedCocoaUnitsAndSortsByRowID() throws {
        try withDatabase { store in
            let since = Date(timeIntervalSinceReferenceDate: 800_000_000)
            let before = since.addingTimeInterval(1)
            let rows = try store.indexedMessageGuids(matching: IndexedSearchFilter(since: since, before: before))
            #expect(rows == ["self", "email", "precise", "phone"])
            let incomingMedia = try store.indexedMessageGuids(matching: IndexedSearchFilter(
                conversationGuid: "chat-alpha", senderHandles: ["(202) 555-0101"], fromMe: false, mediaOnly: true
            ))
            #expect(incomingMedia == ["phone"])
        }
    }

    @Test func sqliteIncludesAnExactFractionalDateBoundary() throws {
        try withDatabase { store in
            let date = Date(timeIntervalSinceReferenceDate: 800_000_000.123)
            let rows = try store.indexedMessageGuids(matching: IndexedSearchFilter(since: date, before: date))
            #expect(rows == ["precise"])
        }
    }

    @Test func sqliteHandlesAreCaseInsensitiveForEmailAndDeduplicateJoinedRows() throws {
        try withDatabase { store in
            let conversations = try store.conversationGuids(matchingHandles: ["mixed@example.test", "2025550101"])
            #expect(conversations == ["chat-beta", "chat-alpha"])
            let fromEmail = try store.indexedMessageGuids(matching: IndexedSearchFilter(
                senderHandles: ["MIXED@example.test"]
            ))
            #expect(fromEmail == ["email"])
            let fromMe = try store.indexedMessageGuids(matching: IndexedSearchFilter(fromMe: true))
            #expect(fromMe == ["self"])
            let noSenders = try store.indexedMessageGuids(matching: IndexedSearchFilter(senderHandles: []))
            #expect(noSenders == [])
            let noFilter = try store.indexedMessageGuids(matching: IndexedSearchFilter())
            #expect(noFilter == nil)
        }
    }

    @Test func threadLinesBeforeFromAndCursorPaginateTimestampTies() async throws {
        let service = makeService()
        let first = try await service.thread(MessagesThreadOptions(
            target: "(202) 555-0101", lines: 1, before: "1h", from: "target"
        ))
        #expect(first.results.flatMap(\.turns).flatMap(\.messages).map(\.id) == ["same-later"])
        let cursor = try #require(first.meta.nextCursor)
        let second = try await service.thread(MessagesThreadOptions(
            target: "(202) 555-0101", lines: 1, before: "1h", from: "target", cursor: cursor
        ))
        #expect(second.results.flatMap(\.turns).flatMap(\.messages).map(\.id) == ["same-earlier"])
    }

    @Test func threadContextDefaultsKeepCompleteTurnsAndAllReachesOlderMessages() async throws {
        let service = makeService()
        let recent = try await service.thread(MessagesThreadOptions(target: "chat-alpha"))
        #expect(recent.results.first?.turns.map { $0.messages.map(\.id) } == [
            ["same-earlier", "same-later"], ["latest"]
        ])
        let all = try await service.thread(MessagesThreadOptions(target: "chat-alpha", all: true))
        #expect(all.results.first?.turns.first?.messages.first?.id == "archived")
        #expect(all.meta.nextCursor == nil)
    }

    @Test func threadSenderFilterPreservesTurnsSeparatedByAnotherSpeaker() async throws {
        let chat = EngineConversationSnapshot(id: "chat-alpha")
        let messages = [
            message("question", row: 1, age: 30),
            message("reply", row: 2, age: 20, selfSent: true),
            message("follow-up", row: 3, age: 10)
        ]
        let service = MessagesExtendedReadService(
            engine: FixtureMessagesReadEngine(conversations: [chat], messagesByConversation: [chat.id: messages]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { Self.stamp }
        )
        let result = try await service.thread(MessagesThreadOptions(target: chat.id, lines: 2, from: "others"))
        #expect(result.results.first?.turns.map { $0.messages.map(\.id) } == [["question"], ["follow-up"]])
    }

    @Test func searchRendersStandaloneSenderReactionAndAttachmentAndDeduplicatesParticipants() async throws {
        let result = try await makeService().search(MessagesSearchOptions(
            query: "RECEIPT", inTarget: "chat-alpha", from: "target", mediaOnly: true
        ))
        let hit = try #require(result.results.first)
        #expect(result.results.count == 1)
        #expect(hit.message.sender == Self.handle)
        #expect(hit.message.reactions == [MessageReactionItem(emoji: "👍", sender: Self.handle)])
        #expect(hit.message.attachments.first?.path == "/tmp/sample-receipt.pdf")
        #expect(hit.participants.map(\.id) == [Self.handle])
    }

    @Test func searchReportsDecodeAndConversationFailuresAlongsideResults() async throws {
        let service = makeService(includeFailures: true)
        let result = try await service.search(MessagesSearchOptions(query: "receipt"))
        #expect(result.exitCode == .runtimeOrUncertainFailure)
        #expect(result.meta.partial && result.meta.partialFailure)
        #expect(result.meta.warnings.count == 2)
        #expect(result.results.map(\.message.id) == ["latest", "same-later", "same-earlier", "archived"])
    }

    @Test func searchRejectsBlankQueryUnscopedTargetAndInvalidCursor() async {
        let service = makeService()
        for options in [
            MessagesSearchOptions(query: " "),
            MessagesSearchOptions(query: "receipt", from: "target"),
            MessagesSearchOptions(query: "receipt", limit: 0),
            MessagesSearchOptions(query: "receipt", cursor: "invalid")
        ] {
            let error = await #expect(throws: SmithError.self) { try await service.search(options) }
            #expect(error?.exitCode == .usageError)
        }
    }

    @Test func whoDistinguishesMissingNameAndDeniedContactsFromRawHandleLookup() async throws {
        let missing = await #expect(throws: SmithError.self) { try await makeService().who(query: "No Match") }
        #expect(missing?.code == "contact_not_found")
        #expect(missing?.exitCode == .notFound)

        let service = makeService(contacts: .denied)
        let denied = await #expect(throws: SmithError.self) { try await service.who(query: "No Match") }
        #expect(denied?.missingPermission == "contacts")
        #expect(denied?.exitCode == .permissionOrGuardBlocked)
        let found = try await service.who(query: "202-555-0101")
        #expect(found.results.map(\.id) == ["chat-alpha"])
        #expect(found.meta.contactsAccess == "denied")
    }
}

private extension MessagesExtendedReadsUnitTests {
    static let handle = "+12025550101"
    static let stamp = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func makeService(
        contacts: ContactsAccessStatus = .granted, includeFailures: Bool = false
    ) -> MessagesExtendedReadService {
        let alpha = EngineConversationSnapshot(
            id: "chat-alpha", participants: [EngineParticipantSnapshot(handle: Self.handle)]
        )
        let error = ConversationInlineError(code: "test_failure", message: "A fixture could not be read.")
        let beta = EngineConversationSnapshot(id: "chat-beta", loadError: includeFailures ? error : nil)
        var messages = [
            message("archived", row: 1, age: 8 * 86_400),
            message("same-earlier", row: 2, age: 3600),
            message("same-later", row: 3, age: 3600, media: true),
            message("latest", row: 4, age: 0, selfSent: true)
        ]
        if includeFailures {
            messages.append(EngineMessageSnapshot(
                id: "unreadable", rowId: 5, threadId: alpha.id, timestamp: Self.stamp,
                senderHandle: Self.handle, isFromMe: false, decodeError: error
            ))
        }
        return MessagesExtendedReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [alpha, beta], messagesByConversation: [alpha.id: messages]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: contacts)),
            now: { Self.stamp }
        )
    }

    func message(
        _ id: String, row: Int64, age: TimeInterval, media: Bool = false, selfSent: Bool = false
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: row, threadId: "chat-alpha", timestamp: Self.stamp.addingTimeInterval(-age),
            senderHandle: selfSent ? "self@example.test" : Self.handle, isFromMe: selfSent, text: "Receipt",
            attachments: media ? [
                EngineAttachmentSnapshot(id: "file", type: "file", srcURL: "file:///tmp/sample-receipt.pdf")
            ] : [],
            reactions: media ? [EngineReactionSnapshot(reactionKey: "like", participantHandle: Self.handle)] : []
        )
    }

    func withDatabase(_ read: (SQLiteChatStore) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cobble-metadata-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try createDatabase(at: url)
        try read(SQLiteChatStore(databaseURL: url))
    }

    func createDatabase(at url: URL) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let schema = """
            CREATE TABLE handle (id TEXT);
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE message (guid TEXT, handle_id INTEGER, is_from_me INTEGER, date INTEGER,
                cache_has_attachments INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            INSERT INTO handle VALUES ('+1 (202) 555-0101'), ('MiXeD@EXAMPLE.TEST');
            INSERT INTO chat VALUES ('chat-alpha'), ('chat-beta');
            INSERT INTO chat_handle_join VALUES (1, 1), (1, 2), (2, 2);
            INSERT INTO message VALUES ('phone', 1, 0, 800000000, 1),
                ('email', 2, 0, 800000001000000000, 0), ('self', NULL, 1, 800000001, 0),
                ('old', 1, 0, 799999999999999000, 0), ('precise', 1, 0, 800000000123000000, 0);
            INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (2, 2), (1, 3), (1, 4), (1, 5);
            """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
    }
}
