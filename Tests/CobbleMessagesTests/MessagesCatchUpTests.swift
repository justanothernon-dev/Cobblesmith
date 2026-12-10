import Foundation
import SQLite3
import SmithIdentity
import SmithTestSupport
import Testing
@testable import CobbleMessages

struct MessagesCatchUpTests {
    private static let cutoff: Int64 = 800_000_000_000_000_000

    @Test func changesBehindTheFirstPageAreReturnedWithoutPagingThroughOlderHistory() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeHistory(at: url)
        let store = SQLiteChatStore(databaseURL: url)
        let engine = LiveBeeperMessagesEngine(chatStore: store)
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        #expect(try store.historyChanges(since: since).keys.sorted() == ["conversation-a", "conversation-b"])
        let window = try MessageReadWindow(since: "1m", before: nil, cursor: nil, now: since.addingTimeInterval(60))
        let firstPage = [message("new", row: 6, offset: 2), message("unchanged", row: 5, offset: -1)]
        let olderPage = [
            message("edited", row: 2, offset: -3, edited: 1),
            retractedMessage("retracted", row: 3, offset: -3, fullUnsend: true),
            retractedMessage("partial-retracted", row: 4, offset: -3, fullUnsend: false)
        ]
        var pageCursors: [Int64?] = []
        var hydrated: [String] = []
        let messages = try await engine.fetchBoundedMessages(
            conversationId: "conversation-a",
            request: MessageHistoryRequest(minTimestamp: since, historyChanges: .lookUp),
            loadPage: { cursor, _ in
                pageCursors.append(cursor)
                if cursor == nil {
                    return MessageHistoryPage(messages: firstPage, boundary: Self.cutoff - 1_000_000_000, hasMore: true)
                }
                return MessageHistoryPage(messages: olderPage, boundary: Self.cutoff - 3_000_000_000, hasMore: false)
            },
            loadMessages: { guids in
                hydrated.append(contentsOf: guids)
                let wanted = Set(guids)
                return olderPage.filter { wanted.contains($0.id) }
            }
        )
        let caughtUp = MessagesReadService.groupTurns(messages.filter { $0.isDisplayable && window.contains($0) })
            .flatMap { $0 }
        #expect(caughtUp.map(\.id) == ["edited", "retracted", "partial-retracted", "new"])
        #expect(caughtUp.first { $0.id == "retracted" }?.isRetracted == true)
        #expect(caughtUp.first { $0.id == "partial-retracted" }?.isRetracted == true)
        #expect(pageCursors == [nil])
        #expect(Set(hydrated) == ["edited", "retracted", "partial-retracted"])
    }

    @Test func recentIncludesAConversationWhoseOnlyActivityWasARetraction() async throws {
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        var retracted = retractedMessage("retracted", row: 3, offset: -3, fullUnsend: true)
        retracted.historyChangeTimestamp = since.addingTimeInterval(1)
        let conversation = EngineConversationSnapshot(id: "conversation-a", timestamp: retracted.timestamp)
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [conversation],
                messagesByConversation: [conversation.id: [retracted]]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { since.addingTimeInterval(60) }
        )
        let recent = try await service.recent(MessagesReadOptions(since: "1m"))
        #expect(recent.results.map(\.id) == [conversation.id])
        let messages = recent.results.flatMap { $0.turns.flatMap(\.messages) }
        #expect(messages.map(\.id) == ["retracted"])
        #expect(messages.first?.isDeleted == true)
        #expect(messages.first?.text == nil)
    }

    @Test func boundedWindowExcludesEditsAndRetractionsAfterBefore() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-before-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeHistory(at: url)
        let store = SQLiteChatStore(databaseURL: url)
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        let before = since.addingTimeInterval(0.5)
        #expect(try store.historyChanges(since: since.addingTimeInterval(0.1), before: before).isEmpty)
        let bounded = try store.historyChanges(since: since, before: before)
        #expect(bounded["conversation-a"]?.keys.sorted() == ["retracted"])
        #expect(bounded["conversation-b"] == nil)

        let postBeforeEdit = message("late-edit", row: 2, offset: -300, edited: 90)
        var postBeforeRetract = retractedMessage("late-retract", row: 3, offset: -300, fullUnsend: true)
        postBeforeRetract.historyChangeTimestamp = since.addingTimeInterval(90)
        let inWindow = message("in-window", row: 5, offset: 10)
        let lateConv = EngineConversationSnapshot(id: "conversation-late", timestamp: postBeforeEdit.timestamp)
        let inWindowConv = EngineConversationSnapshot(id: "conversation-ok", timestamp: inWindow.timestamp)
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [lateConv, inWindowConv],
                messagesByConversation: [
                    lateConv.id: [postBeforeEdit, postBeforeRetract],
                    inWindowConv.id: [inWindow]
                ]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { since.addingTimeInterval(120) }
        )
        let recent = try await service.recent(MessagesReadOptions(since: "2m", before: "1m"))
        #expect(recent.results.map(\.id) == ["conversation-ok"])
        let thread = try await service.thread(
            MessagesThreadOptions(target: lateConv.id, since: "2m", before: "1m")
        )
        #expect(thread.results.first?.turns.isEmpty == true)
    }

    @Test func paginatedThreadWithSinceAndCursorRecoversOlderEditAfterCursorTimestamp() async throws {
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        let editedOlder = EngineMessageSnapshot(
            id: "edited-old", rowId: 2, threadId: "conversation-a",
            timestamp: since.addingTimeInterval(-3600),
            editedTimestamp: since.addingTimeInterval(59),
            senderHandle: "alice@example.test", isFromMe: false
        )
        let turn1 = EngineMessageSnapshot(
            id: "newer-1", rowId: 5, threadId: "conversation-a",
            timestamp: since.addingTimeInterval(50), senderHandle: "bob@example.test", isFromMe: true
        )
        let turn2 = EngineMessageSnapshot(
            id: "newer-2", rowId: 6, threadId: "conversation-a",
            timestamp: since.addingTimeInterval(55), senderHandle: "alice@example.test", isFromMe: false
        )
        let conversation = EngineConversationSnapshot(id: "conversation-a", timestamp: turn2.timestamp)
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [conversation],
                messagesByConversation: [conversation.id: [editedOlder, turn1, turn2]]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { since.addingTimeInterval(60) }
        )
        let page1 = try await service.thread(MessagesThreadOptions(target: conversation.id, since: "1m"))
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try await service.thread(
            MessagesThreadOptions(target: conversation.id, since: "1m", cursor: cursor)
        )
        let page2IDs = page2.results.flatMap { $0.turns.flatMap(\.messages) }.map(\.id)
        #expect(page2IDs == ["edited-old"])

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-cursor-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeHistory(at: url)
        let engine = LiveBeeperMessagesEngine(chatStore: SQLiteChatStore(databaseURL: url))
        let pageCursor = MessagesCursor(message: message("anchor", row: 5, offset: 0))
        let olderEdited = message("edited", row: 2, offset: -3, edited: 1)
        let fetched = try await engine.fetchBoundedMessages(
            conversationId: "conversation-a",
            request: MessageHistoryRequest(
                minTimestamp: since, maxTimestamp: nil, cursor: pageCursor, historyChanges: .lookUp
            ),
            loadPage: { _, _ in
                MessageHistoryPage(messages: [message("unchanged", row: 5, offset: -1)],
                                   boundary: Self.cutoff - 1_000_000_000, hasMore: true)
            },
            loadMessages: { guids in guids.contains("edited") ? [olderEdited] : [] }
        )
        #expect(fetched.map(\.id).contains("edited"))
    }

    @Test func boundedTurnRequestStillRecoversOlderLateEdits() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-bounded-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeHistory(at: url)
        let engine = LiveBeeperMessagesEngine(chatStore: SQLiteChatStore(databaseURL: url))
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        let firstPage = [
            EngineMessageSnapshot(
                id: "new-3", rowId: 8, threadId: "conversation-a",
                timestamp: since.addingTimeInterval(3), senderHandle: "alice@example.test", isFromMe: false
            ),
            EngineMessageSnapshot(
                id: "new-2", rowId: 7, threadId: "conversation-a",
                timestamp: since.addingTimeInterval(2), senderHandle: "bob@example.test", isFromMe: true
            ),
            EngineMessageSnapshot(
                id: "new-1", rowId: 6, threadId: "conversation-a",
                timestamp: since.addingTimeInterval(1), senderHandle: "alice@example.test", isFromMe: false
            )
        ]
        let olderPage = [message("edited", row: 2, offset: -3, edited: 1)]
        let messages = try await engine.fetchBoundedMessages(
            conversationId: "conversation-a",
            request: MessageHistoryRequest(minTimestamp: since, minTurnCount: 2, historyChanges: .lookUp),
            loadPage: { _, _ in
                MessageHistoryPage(messages: firstPage, boundary: Self.cutoff + 1_000_000_000, hasMore: true)
            },
            loadMessages: { guids in
                let wanted = Set(guids)
                return olderPage.filter { wanted.contains($0.id) }
            }
        )
        #expect(messages.map(\.id).contains("edited"))
    }

    @Test func recentRanksRecentlyEditedOlderConversationAheadOfStaleOnes() async throws {
        let since = MessagesFormatting.cocoaDate(Self.cutoff)
        let editedOlder = message("edited-old", row: 2, offset: -3600, edited: 50)
        let quietNewer = EngineMessageSnapshot(
            id: "quiet-new", rowId: 5, threadId: "conversation-b",
            timestamp: since.addingTimeInterval(10), senderHandle: "sender@example.test", isFromMe: false
        )
        let editedConversation = EngineConversationSnapshot(id: "conversation-a", timestamp: editedOlder.timestamp)
        let newerConversation = EngineConversationSnapshot(id: "conversation-b", timestamp: quietNewer.timestamp)
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [newerConversation, editedConversation],
                messagesByConversation: [
                    editedConversation.id: [editedOlder],
                    newerConversation.id: [quietNewer]
                ]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { since.addingTimeInterval(60) }
        )
        let recent = try await service.recent(MessagesReadOptions(limit: 1, since: "1m"))
        #expect(recent.results.map(\.id) == ["conversation-a"])
        #expect(recent.outcome.nextCursor != nil)
    }

    private func message(
        _ id: String, row: Int64, offset: Int64, edited: Int64? = nil, deleted: Bool = false
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: row, threadId: "conversation-a",
            timestamp: MessagesFormatting.cocoaDate(Self.cutoff + offset * 1_000_000_000),
            editedTimestamp: edited.map { MessagesFormatting.cocoaDate(Self.cutoff + $0 * 1_000_000_000) },
            senderHandle: "sender@example.test", isFromMe: false, isDeleted: deleted
        )
    }

    private func retractedMessage(_ id: String, row: Int64, offset: Int64, fullUnsend: Bool) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: row, threadId: "conversation-a",
            timestamp: MessagesFormatting.cocoaDate(Self.cutoff + offset * 1_000_000_000),
            senderHandle: "sender@example.test", isFromMe: false,
            text: "{{sender}} unsent a message", isDeleted: fullUnsend, isAction: true
        )
    }

    private func makeHistory(at url: URL) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let sql = """
            CREATE TABLE chat (guid TEXT UNIQUE);
            CREATE TABLE message (guid TEXT UNIQUE, date INTEGER, date_edited INTEGER, date_retracted INTEGER);
            CREATE INDEX message_idx_date_edited ON message (date_edited);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER,
                PRIMARY KEY (chat_id, message_id));
            INSERT INTO chat VALUES ('conversation-a'), ('conversation-b');
            INSERT INTO message VALUES
                ('stale',             799999996000000000, 799999999000000000, 0),
                ('edited',            799999997000000000, 800000001000000000, 0),
                ('retracted',         799999997000000000, 800000000000000000, 800000001000000000),
                ('partial-retracted', 799999997000000000, 800000001000000000, 0),
                ('unrelated',         799999997000000000, 800000001000000000, 800000001000000000),
                ('unchanged',         799999999000000000, 0, 0),
                ('new',               800000002000000000, 0, 0);
            INSERT INTO chat_message_join SELECT CASE WHEN guid = 'unrelated' THEN 2 ELSE 1 END, rowid, date
                FROM message;
            """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }
}

extension MessagesCatchUpTests {
    @Test("SQLite preserves the raw history frontier and pages undated Conversations past Recently Deleted")
    func rawHistoryFrontierAndUndatedPage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("frontier-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let schema = """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE message (guid TEXT);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
            CREATE TABLE chat_recoverable_message_join (chat_id INTEGER);
            INSERT INTO chat VALUES ('history'), ('undated-old'), ('undated-new'), ('recently-deleted');
            INSERT INTO chat_recoverable_message_join VALUES (4);
            WITH RECURSIVE seq(id) AS (SELECT 1 UNION ALL SELECT id + 1 FROM seq WHERE id < 22)
            INSERT INTO message SELECT 'message-' || id FROM seq;
            INSERT INTO chat_message_join SELECT 1, ROWID, CASE WHEN ROWID = 1 THEN 90 ELSE 100 END FROM message;
            """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
        let store = SQLiteChatStore(databaseURL: url)
        #expect(try store.oldestJoinDateBefore(conversationID: "history", beforeRawDate: nil, limit: 20) == 100)
        #expect(try store.messageGuids(conversationID: "history", rawDate: 100).last == "message-2")
        #expect(try store.oldestJoinDateBefore(conversationID: "history", beforeRawDate: 100, limit: 20) == 90)
        #expect(try store.oldestJoinDateBefore(conversationID: "history", beforeRawDate: 90, limit: 20) == nil)
        let undated = try store.undatedConversationIDs(beforeRowID: nil, limit: 1)
        #expect(undated.map(\.id) == ["undated-new"])
        let olderUndated = try store.undatedConversationIDs(beforeRowID: undated.first?.rowID, limit: 20)
        #expect(olderUndated.map(\.id) == ["undated-old"])
    }
}
