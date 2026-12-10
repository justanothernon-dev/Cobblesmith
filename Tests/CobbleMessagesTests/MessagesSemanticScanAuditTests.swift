@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithSQLite
import Testing

@Suite("Messages Semantic Index byte-budget paging and macOS 27 audit")
struct MessagesSemanticScanAuditTests {
    @Test("Byte-budget scan splits an oversized single Conversation and resumes cleanly")
    func byteBudgetSplitsOversizedConversation() throws {
        let dir = try Self.makeTempDir("split")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("chat.db")
        let expectedChat1 = try Self.seedSplitFixture(at: dbURL)

        let store = SQLiteChatStore(databaseURL: dbURL)
        var cursor = MessagesSemanticScanCursor()
        var pages = 0
        var sawPartial = false
        var collectedByChat: [String: [String]] = [:]
        while true {
            let batch = try store.scanConversationsForIndexing(cursor: cursor, limit: 400, maxBytes: 420)
            pages += 1
            #expect(pages < 20)
            for conv in batch.conversations {
                if conv.isPartial == true { sawPartial = true }
                collectedByChat[conv.id, default: []] += conv.lines.map(\.text)
            }
            guard let next = batch.nextCursor else { break }
            cursor = try MessagesSemanticScanCursor.parse(next)
        }
        #expect(sawPartial)
        #expect(pages >= 3)
        #expect(collectedByChat["iMessage;-;+15550100201"] == expectedChat1)
        #expect(collectedByChat["iMessage;-;+15550100202"] == ["Second chat line"])
    }

    @Test("Scan honors macOS 27 summary-info unsends, edited attributedBody, schedule/detonated filters, and warnings")
    func macOS27UnsendsEditsFiltersAndWarnings() throws {
        let dir = try Self.makeTempDir("audit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("chat.db")
        try Self.seedAuditFixture(at: dbURL)

        let failingContacts = ContactResolver(store: ThrowingContactStore())
        let store = SQLiteChatStore(databaseURL: dbURL)
        let batch = try store.scanConversationsForIndexing(contactResolver: failingContacts)
        #expect(batch.conversations.count == 1)
        #expect(batch.conversations[0].lines.map(\.text) == ["Updated edited text"])
        #expect(batch.warnings.contains { $0.contains("attributedBody") })
        #expect(batch.warnings.contains { $0.contains("Contact Resolution") })
    }

    @Test("Incremental scan rewinds m.date by 180s to catch macOS 27 undo-sends with date_retracted == 0")
    func incrementalUndoSendRewindCatchesRecentUnsend() throws {
        let dir = try Self.makeTempDir("rewind")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("chat.db")
        let writable = try SmithSQLiteWritableDatabase(path: dbURL.path)
        try Self.createFullSchema(in: writable)
        try writable.run(
            "INSERT INTO chat (ROWID, guid, chat_identifier) VALUES (1, 'iMessage;-;+15550100401', '+15550100401')"
        )
        try writable.run("INSERT INTO handle (ROWID, id) VALUES (1, '+15550100401')")
        try writable.run("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1)")

        let sinceEpoch: Int64 = 1_750_000_000
        let retractedPlist = try PropertyListSerialization.data(
            fromPropertyList: ["rp": [0], "otr": ["0": ["lo": 0, "le": 5]]], format: .binary, options: 0
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, date_retracted, "
                + "message_summary_info) VALUES (1, 'm-1', NULL, 0, 1, ?, 0, ?)",
            [.integer(Self.cocoaNanos(epochSeconds: sinceEpoch - 90)), .blob(retractedPlist)]
        )
        try writable.run("INSERT INTO chat_message_join (chat_id, message_id) VALUES (1, 1)")

        let batch = try SQLiteChatStore(databaseURL: dbURL).scanConversationsForIndexing(
            since: Date(timeIntervalSince1970: TimeInterval(sinceEpoch)),
            windowStart: Date(timeIntervalSince1970: TimeInterval(sinceEpoch - 3_600))
        )
        #expect(batch.conversations.map(\.id) == ["iMessage;-;+15550100401"])
        #expect(batch.conversations[0].lines.isEmpty)
    }

    private static func seedSplitFixture(at dbURL: URL) throws -> [String] {
        let writable = try SmithSQLiteWritableDatabase(path: dbURL.path)
        try createFullSchema(in: writable)
        try writable.run(
            "INSERT INTO chat (ROWID, guid, chat_identifier) VALUES (1, 'iMessage;-;+15550100201', '+15550100201')"
        )
        try writable.run(
            "INSERT INTO chat (ROWID, guid, chat_identifier) VALUES (2, 'iMessage;-;+15550100202', '+15550100202')"
        )
        try writable.run("INSERT INTO handle (ROWID, id) VALUES (1, '+15550100201'), (2, '+15550100202')")
        try writable.run("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1), (2, 2)")

        let expected = (1...6).map { idx in
            "Message number \(idx) with enough repeated text payload to force mid-conversation pagination cleanly"
        }
        for (idx, body) in expected.enumerated() {
            let rowID = Int64(100 + idx)
            let epoch: Int64 = 1_730_000_000 + Int64(idx == 2 ? 60 : idx * 60)
            try writable.run(
                "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date) VALUES (?, ?, ?, 1, 0, ?)",
                [.integer(rowID), .text("m-\(rowID)"), .text(body), .integer(cocoaNanos(epochSeconds: epoch))]
            )
            try writable.run("INSERT INTO chat_message_join (chat_id, message_id) VALUES (1, ?)", [.integer(rowID)])
        }
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date) "
                + "VALUES (200, 'm-200', 'Second chat line', 2, 0, ?)",
            [.integer(cocoaNanos(epochSeconds: 1_730_001_000))]
        )
        try writable.run("INSERT INTO chat_message_join (chat_id, message_id) VALUES (2, 200)")
        return expected
    }

    private static func seedAuditFixture(at dbURL: URL) throws {
        let writable = try SmithSQLiteWritableDatabase(path: dbURL.path)
        try createFullSchema(in: writable)
        try writable.run(
            "INSERT INTO chat (ROWID, guid, chat_identifier) VALUES (1, 'iMessage;-;+15550100301', '+15550100301')"
        )
        try writable.run("INSERT INTO handle (ROWID, id) VALUES (1, '+15550100301')")
        try writable.run("INSERT INTO chat_handle_join (chat_id, handle_id) VALUES (1, 1)")

        let retractedPlist = try PropertyListSerialization.data(
            fromPropertyList: ["rp": [0], "otr": ["0": ["lo": 0, "le": 12]]], format: .binary, options: 0
        )
        let editedBody = NSArchiver.archivedData(withRootObject: NSAttributedString(string: "Updated edited text"))
        let baseEpoch: Int64 = 1_740_000_000

        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, date_retracted, "
                + "message_summary_info) VALUES (1, 'm-1', 'Ghost retracted text', 1, 0, ?, 0, ?)",
            [.integer(cocoaNanos(epochSeconds: baseEpoch)), .blob(retractedPlist)]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, is_from_me, date, date_edited) "
                + "VALUES (2, 'm-2', 'Stale pre-edit text', ?, 1, 0, ?, ?)",
            [
                .blob(editedBody), .integer(cocoaNanos(epochSeconds: baseEpoch + 60)),
                .integer(cocoaNanos(epochSeconds: baseEpoch + 90))
            ]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, schedule_type) "
                + "VALUES (3, 'm-3', 'Pending scheduled text', 0, 1, ?, 2)",
            [.integer(cocoaNanos(epochSeconds: baseEpoch + 120))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, handle_id, is_from_me, date, was_detonated) "
                + "VALUES (4, 'm-4', 'Detonated text', 1, 0, ?, 1)",
            [.integer(cocoaNanos(epochSeconds: baseEpoch + 180))]
        )
        try writable.run(
            "INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, is_from_me, date) "
                + "VALUES (5, 'm-5', NULL, ?, 1, 0, ?)",
            [.blob(Data([0xDE, 0xAD, 0xBE, 0xEF])), .integer(cocoaNanos(epochSeconds: baseEpoch + 240))]
        )
        try writable.run("INSERT INTO chat_message_join (chat_id, message_id) VALUES (1,1),(1,2),(1,3),(1,4),(1,5)")
    }

    private static func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-scan-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cocoaNanos(epochSeconds: Int64) -> Int64 {
        Int64((Date(timeIntervalSince1970: TimeInterval(epochSeconds)).timeIntervalSinceReferenceDate * 1e9).rounded())
    }

    private static func createFullSchema(in writable: SmithSQLiteWritableDatabase) throws {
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
                message_summary_info BLOB, schedule_type INTEGER DEFAULT 0, was_detonated INTEGER DEFAULT 0,
                item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0
            );
            CREATE TABLE chat_message_join (
                chat_id INTEGER NOT NULL, message_id INTEGER NOT NULL, message_date INTEGER DEFAULT 0
            );
            """)
    }
}

private struct ThrowingContactStore: ContactStore {
    struct StoreFailure: Error {}
    func authorizationStatus() -> ContactsAccessStatus { .granted }
    func hasNotesEntitlement() -> Bool { false }
    func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] { throw StoreFailure() }
    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? { nil }
}
