import SmithTestSupport
import Foundation
@testable import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SQLite3
import Testing

private struct CustomTextError: Error, CustomStringConvertible {
    let description: String
}

private final class SecondItemRuntimeErrorWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        let count = lock.withLock { calls += 1; return calls }
        if count == 1 { return .verified(messageId: "verified-item-1") }
        throw CustomTextError(description: "transient database failure")
    }
    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func isConversationUnread(conversationId: String) async throws -> Bool { false }
    func newestIncomingMessages(conversationId: String, afterMessageId: String)
        async throws -> [SmithErrorMessagePreview] { [] }
    func matchingConversations(normalizedHandles: Set<String>)
        async throws -> [ParticipantConversationSnapshot] { [] }
    func dispose() async throws {}
}

struct MessagesSearchAndBatchEdgeTests {
    @Test func multiChatJoinDeduplicationPreservesRawSQLHitLimit() throws {
        let searchDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-r3-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: searchDB) }
        var database: OpaquePointer?
        try #require(sqlite3_open(searchDB.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE handle (id TEXT);
            CREATE TABLE message (guid TEXT, handle_id INTEGER, is_from_me INTEGER,
                date INTEGER, cache_has_attachments INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            INSERT INTO chat VALUES ('c1'), ('c2');
            INSERT INTO message VALUES ('m1', 1, 1, 800000003000000000, 0),
                ('m2', 1, 1, 800000002000000000, 0), ('m3', 1, 1, 800000001000000000, 0);
            INSERT INTO chat_message_join VALUES (1, 1), (2, 1), (1, 2), (1, 3);
            """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)

        let batch = try SQLiteChatStore(databaseURL: searchDB)
            .indexedSearchRows(matching: IndexedSearchFilter(fromMe: true), limit: 3)
        #expect(batch.rows.count == 2 && batch.hitLimit == true)

        let unlimited = try SQLiteChatStore(databaseURL: searchDB)
            .indexedSearchRows(matching: IndexedSearchFilter(fromMe: true), limit: 10)
        #expect(unlimited.rows.count == 3 && unlimited.hitLimit == false)
    }

    @Test func describeErrorPrefersCustomStringConvertibleOverOpaqueNSErrorBridge() {
        let err = CustomTextError(description: "Notify Anyway button not found")
        #expect(MessagesAdvancedWriteService.describeError(err) == "Notify Anyway button not found")
    }

    @Test func watchMaxRowIdAndGapCheckProtectUnjoinedIntermediateRow() throws {
        let watchDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-watch-gap-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: watchDB) }
        var database: OpaquePointer?
        try #require(sqlite3_open(watchDB.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, associated_message_type INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            INSERT INTO chat VALUES ('c1');
            INSERT INTO message VALUES (101, 'm101-unjoined', 0), (102, 'm102', 0),
                (103, 'm103', 0), (104, 'm104-tail-unjoined', 0);
            INSERT INTO chat_message_join VALUES (1, 102), (1, 103);
            """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
        let store = SQLiteChatStore(databaseURL: watchDB)
        #expect(try store.currentMaxMessageRowId() == 103)
        #expect(try store.unjoinedMinimumRowId(after: 100) == 101)
        #expect(try store.unjoinedMinimumRowId(after: 101) == 104)
        #expect(try store.unjoinedMinimumRowId(after: 104) == nil)
    }

    @Test func sinceFilterRecoversOlderMessageEditedAfterCutoffAndRejectsBareAtHandle() async throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let chatID = "iMessage;-;peer@example.invalid"
        let edited = EngineMessageSnapshot(
            id: "m-edited", rowId: 10, threadId: chatID,
            timestamp: now.addingTimeInterval(-600),
            editedTimestamp: now.addingTimeInterval(-60),
            senderHandle: "peer@example.invalid", isFromMe: false, text: "Updated after downtime"
        )
        let ext = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)],
                                              messagesByConversation: [chatID: [edited]]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
        let out = try await ext.thread(.init(target: chatID, since: "5m"))
        let ids = out.results.flatMap(\.turns).flatMap(\.messages).map(\.id)
        #expect(ids == ["m-edited"])

        #expect(!MessagesHandle.looksLikeHandle("@"))
        #expect(!MessagesHandle.looksLikeHandle("user@localhost"))
        #expect(MessagesHandle.looksLikeHandle("user@example.invalid"))
    }

    @Test func midBatchRuntimeErrorPreservesEarlierVerifiedReceipt() async throws {
        let chatID = "iMessage;-;peer@example.invalid"
        let svc = MessagesWriteService(
            writeEngine: SecondItemRuntimeErrorWriteEngine(),
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)]),
            runtime: FixtureSecondaryMessagesRuntime()
        )
        let out = try await svc.send(.init(target: chatID, texts: ["First", "Second", "Third"]))
        #expect(out.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(out.results.map(\.status) == ["verified", "uncertain", "not_sent"])
        #expect(out.results[0].sentMessageId == "verified-item-1")
        #expect(out.results[1].retrySafe == false)
    }
}
