@testable import CobbleMessages
import SmithCore
import Foundation
import SmithIdentity
import SmithSQLite
import SmithTestSupport
import Testing

@Suite("SQLiteChatStore bulk Semantic Index scan")
struct MessagesSemanticScanTests {
    @Test("Full scan pages Conversations, decodes attributedBody, resolves Contacts, and skips tapbacks/unsent rows")
    func fullScanPagesAndDecodesAttributedBody() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-msg-scan-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("chat.db")
        try Self.seedChatDatabase(at: dbURL)

        let resolver = ContactResolver(
            store: FixtureContactStore(status: .granted, cards: [
                ContactCard(id: "card-example", displayName: "Example Person", phoneHandles: ["+15550100101"])
            ])
        )
        let store = SQLiteChatStore(databaseURL: dbURL)

        let page1 = try store.scanConversationsForIndexing(limit: 1, contactResolver: resolver)
        #expect(page1.conversations.count == 1)
        #expect(page1.nextCursor == "1")
        #expect(page1.conversations[0].id == "iMessage;-;+15550100101")
        #expect(page1.conversations[0].title == "Example Person")
        #expect(page1.conversations[0].lines == [
            MessagesSemanticLine(speaker: "Example Person", text: "Roofing quote came in", timestamp: 1_710_000_000),
            MessagesSemanticLine(speaker: "Me", text: "Decoded from attributedBody", timestamp: 1_710_000_120)
        ])

        let afterCursor = Int64(page1.nextCursor ?? "0") ?? 0
        let page2 = try store.scanConversationsForIndexing(afterRowID: afterCursor, limit: 2, contactResolver: resolver)
        #expect(page2.nextCursor == nil)
        #expect(page2.conversations.map(\.id) == ["SMS;-;55501", "iMessage;-;owner@example.com"])
        #expect(page2.conversations[0].lines.map(\.text) == ["Flight JL42 boarding at Gate B12"])
        #expect(page1.conversations[0].isSelfChat == nil)
        #expect(page2.conversations[0].isSelfChat == nil)
        #expect(page2.conversations[1].isSelfChat == true)
    }

    @Test("Exclusions match full Conversation IDs or one-to-one Handles, case-insensitively, and nothing else")
    func exclusionMatchesIDsAndHandles() {
        let patterns = ["+15550100199", "iMessage;+;chat-group-7", "  Agent@Example.com ", ""]
        #expect(MessagesConversationExclusion.matches("any;-;+15550100199", patterns: patterns))
        #expect(MessagesConversationExclusion.matches("iMessage;+;chat-group-7", patterns: patterns))
        #expect(MessagesConversationExclusion.matches("iMessage;-;agent@example.com", patterns: patterns))
        #expect(!MessagesConversationExclusion.matches("any;-;+155501001990", patterns: patterns))
        #expect(!MessagesConversationExclusion.matches("any;+;chat-with-+15550100199", patterns: patterns))
        #expect(!MessagesConversationExclusion.matches("any;-;+15550100101", patterns: []))
    }

    @Test("Incremental scan returns only Conversations active since cutoff with full session-window lines")
    func incrementalScanFiltersChangedConversationsWithWindow() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-msg-inc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbURL = dir.appendingPathComponent("chat.db")
        try Self.seedChatDatabase(at: dbURL)

        let store = SQLiteChatStore(databaseURL: dbURL)
        let since = Date(timeIntervalSince1970: 1_720_000_000)
        let windowStart = Date(timeIntervalSince1970: 1_719_995_000)
        let delta = try store.scanConversationsForIndexing(since: since, windowStart: windowStart)
        #expect(delta.conversations.map(\.id) == ["SMS;-;55501"])
        #expect(delta.conversations[0].lines.map(\.text) == ["Flight JL42 boarding at Gate B12"])
    }
}

extension MessagesSemanticScanTests {
    fileprivate static func cocoaNanos(epochSeconds: Int64) -> Int64 {
        let date = Date(timeIntervalSince1970: TimeInterval(epochSeconds))
        return Int64((date.timeIntervalSinceReferenceDate * 1_000_000_000).rounded())
    }

    fileprivate static func seedChatDatabase(at url: URL) throws {
        let writable = try SmithSQLiteWritableDatabase(path: url.path)
        try createChatTables(in: writable)
        try insertFixtureRows(in: writable)
        try insertSelfChatRows(in: writable)
    }

    private static func insertSelfChatRows(in writable: SmithSQLiteWritableDatabase) throws {
        try writable.run(
            "INSERT INTO chat (ROWID, guid, display_name, chat_identifier, last_addressed_handle, account_login) "
                + "VALUES (3, 'iMessage;-;owner@example.com', NULL, 'owner@example.com', NULL, 'E:Owner@example.com')"
        )
        try writable.run("UPDATE chat SET last_addressed_handle = 'owner@example.com' WHERE ROWID = 1")
        try writable.run("INSERT INTO handle (ROWID, id) VALUES (3, 'owner@example.com')")
        try writable.run("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (3, 3)")
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date) "
                + "VALUES (30, 'm-30', 'Note to self digest', 3, 1, ?)",
            [.integer(cocoaNanos(epochSeconds: 1_710_000_300))]
        )
        try writable.run("INSERT INTO chat_message_join (chat_id, message_id) VALUES (3, 30)")
    }

    private static func createChatTables(in writable: SmithSQLiteWritableDatabase) throws {
        try writable.execute("""
            CREATE TABLE chat (
                ROWID INTEGER PRIMARY KEY, guid TEXT NOT NULL, display_name TEXT, chat_identifier TEXT,
                last_addressed_handle TEXT, account_login TEXT
            );
            CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT NOT NULL);
            CREATE TABLE chat_handle_join (chat_id INTEGER NOT NULL, handle_id INTEGER NOT NULL);
            CREATE TABLE message (
                ROWID INTEGER PRIMARY KEY, guid TEXT NOT NULL, text TEXT, attributedBody BLOB,
                handle_id INTEGER DEFAULT 0, is_from_me INTEGER DEFAULT 0, date INTEGER DEFAULT 0,
                date_edited INTEGER DEFAULT 0, date_retracted INTEGER DEFAULT 0,
                item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0
            );
            CREATE TABLE chat_message_join (
                chat_id INTEGER NOT NULL, message_id INTEGER NOT NULL, message_date INTEGER DEFAULT 0
            );
            """)
    }

    private static func insertFixtureRows(in writable: SmithSQLiteWritableDatabase) throws {
        try writable.run(
            "INSERT INTO chat (ROWID, guid, display_name, chat_identifier) "
                + "VALUES (1, 'iMessage;-;+15550100101', '', '+15550100101')"
        )
        try writable.run(
            "INSERT INTO chat (ROWID, guid, display_name, chat_identifier) VALUES (2, 'SMS;-;55501', NULL, '55501')"
        )
        try writable.run("INSERT INTO handle (ROWID, id) VALUES (1, '+15550100101'), (2, '55501')")
        try writable.run("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1), (2, 2)")

        let archived = NSArchiver.archivedData(
            withRootObject: NSAttributedString(string: "\u{FFFC} Decoded from attributedBody ")
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date) "
                + "VALUES (10, 'm-10', 'Roofing quote came in', 1, 0, ?)",
            [.integer(cocoaNanos(epochSeconds: 1_710_000_000))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, is_from_me, date) "
                + "VALUES (11, 'm-11', NULL, ?, 0, 1, ?)",
            [.blob(archived), .integer(cocoaNanos(epochSeconds: 1_710_000_120))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, associated_message_type) "
                + "VALUES (12, 'm-12', 'Liked \"Roofing quote\"', 1, 0, ?, 2000)",
            [.integer(cocoaNanos(epochSeconds: 1_710_000_200))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, date_retracted) "
                + "VALUES (13, 'm-13', 'Secret unsent draft', 0, 1, ?, ?)",
            [.integer(cocoaNanos(epochSeconds: 1_710_000_240)), .integer(cocoaNanos(epochSeconds: 1_710_000_250))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date) "
                + "VALUES (20, 'm-20', 'Flight JL42 boarding at Gate B12', 2, 0, ?)",
            [.integer(cocoaNanos(epochSeconds: 1_720_000_060))]
        )
        try writable.run(
            "INSERT INTO chat_message_join (chat_id, message_id) VALUES (1, 10), (1, 11), (1, 12), (1, 13), (2, 20)"
        )
    }
}

extension MessagesSemanticScanTests {
    /// The exact argument shapes `cobble search` sends. `--direct` stops each one after parsing, at the
    /// host-only route, so a renamed flag fails as a usage error instead.
    @Test("index-scan and hydration caller arguments parse and reach the host-only route", arguments: [
        ["messages", "index-scan", "--limit", "400"],
        ["messages", "index-scan", "--limit", "400", "--since", "2026-11-01T00:00:00Z",
         "--window-start", "2026-10-01T00:00:00Z"],
        ["messages", "thread", "iMessage;-;+15550100101", "--view", "summary",
         "--since", "2026-11-01T00:00:00Z", "--before", "2026-11-02T00:00:00Z", "--all"],
        ["messages", "thread", "iMessage;-;+15550100101", "--view", "summary", "--lines", "5"]
    ])
    func searchHostSourceArgumentsRoute(arguments: [String]) async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-scan-args-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let output = try await TestCLI.runIsolated(binary, arguments + ["--direct"], home: home.path)
        #expect(output.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(output.stdout.contains("direct_not_allowed"))
    }
}
