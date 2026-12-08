import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import SQLite3
import Testing

/// `owe` drops Conversations `chat.db` proves the user answered last, such as with an Apple Cash payment
/// Beeper cannot map, and never adds one.
@Suite("Messages owe last speaker from chat.db")
struct MessagesOweLastSpeakerTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    @Test("chatMetadata reports the newest visible non-reaction, non-retracted sender")
    func metadataLastSpeaker() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ls-\(UUID().uuidString.prefix(8)).db")
        defer { try? FileManager.default.removeItem(at: url) }
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        let schema = """
        CREATE TABLE chat (guid TEXT, last_read_message_timestamp INTEGER DEFAULT 0);
        CREATE TABLE message (guid TEXT, date INTEGER, date_read INTEGER DEFAULT 0, is_from_me INTEGER,
            is_read INTEGER DEFAULT 1, item_type INTEGER DEFAULT 0, is_finished INTEGER DEFAULT 1,
            is_system_message INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0,
            date_retracted INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        INSERT INTO chat (guid) VALUES ('c-paid'), ('c-tapback'), ('c-owed'), ('c-unsent'), ('c-empty');
        INSERT INTO message (guid, date, is_from_me, associated_message_type, date_retracted) VALUES
          ('p1', 100, 0, 0, 0), ('p2', 200, 1, 0, 0),
          ('t1', 100, 1, 0, 0), ('t2', 200, 0, 2001, 0),
          ('o1', 100, 1, 0, 0), ('o2', 200, 0, 0, 0),
          ('u1', 100, 0, 0, 0), ('u2', 200, 1, 0, 900);
        INSERT INTO chat_message_join VALUES
          (1, 1, 100), (1, 2, 200), (2, 3, 100), (2, 4, 200), (3, 5, 100), (3, 6, 200), (4, 7, 100), (4, 8, 200);
        """
        let created = sqlite3_exec(database, schema, nil, nil, nil)
        sqlite3_close(database)
        try #require(created == SQLITE_OK)
        let meta = try SQLiteChatStore(databaseURL: url)
            .chatMetadata(guids: ["c-paid", "c-tapback", "c-owed", "c-unsent", "c-empty"])
        // p2 stands in for an outgoing Apple Cash row: is_from_me = 1, associated_message_type = 0, no text.
        #expect(meta["c-paid"]?.lastSpeakerIsSelf == true)
        #expect(meta["c-tapback"]?.lastSpeakerIsSelf == true)
        #expect(meta["c-owed"]?.lastSpeakerIsSelf == false)
        #expect(meta["c-unsent"]?.lastSpeakerIsSelf == false)
        #expect(meta["c-empty"]?.lastSpeakerIsSelf == nil)
    }

    @Test("owe drops a Conversation chat.db says the user answered, even when Beeper shows an incoming last")
    func oweDropsAnsweredConversation() async throws {
        let paid = Self.conversation("chat-paid", lastSpeakerIsSelf: true)
        let owed = Self.conversation("chat-owed", lastSpeakerIsSelf: false)
        let engine = FixtureMessagesReadEngine(conversations: [paid, owed], messagesByConversation: [
            paid.id: [Self.message("p-in", in: paid.id, fromMe: false)],
            owed.id: [Self.message("o-in", in: owed.id, fromMe: false)]
        ])
        let output = try await Self.service(engine).owe()
        #expect(output.results.map(\.id) == ["chat-owed"])
    }

    @Test("chat.db never adds a Conversation the loaded Messages show the user answered")
    func oweNeverAdds() async throws {
        let mine = Self.conversation("chat-mine", lastSpeakerIsSelf: false)
        let engine = FixtureMessagesReadEngine(conversations: [mine], messagesByConversation: [
            mine.id: [Self.message("m-out", in: mine.id, fromMe: true)]
        ])
        #expect(try await Self.service(engine).owe().results.isEmpty)
    }

    @Test("A before bound ignores chat.db's whole-history answer")
    func beforeBoundIgnoresChatDb() async throws {
        let paid = Self.conversation("chat-paid", lastSpeakerIsSelf: true)
        let engine = FixtureMessagesReadEngine(conversations: [paid], messagesByConversation: [
            paid.id: [Self.message("p-in", in: paid.id, fromMe: false)]
        ])
        let output = try await Self.service(engine).owe(MessagesReadOptions(before: "2026-11-29T12:00:00Z"))
        #expect(output.results.map(\.id) == ["chat-paid"])
    }

    private static func service(_ engine: FixtureMessagesReadEngine) -> MessagesReadService {
        let now = fixedNow
        return MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)), now: { now }
        )
    }

    private static func conversation(_ id: String, lastSpeakerIsSelf: Bool?) -> EngineConversationSnapshot {
        EngineConversationSnapshot(
            id: id, rowId: Int64(id.count), timestamp: fixedNow.addingTimeInterval(-60),
            participants: [EngineParticipantSnapshot(handle: "+15550100111"),
                           EngineParticipantSnapshot(handle: "+15550100199", isSelf: true)],
            lastSpeakerIsSelf: lastSpeakerIsSelf
        )
    }

    private static func message(_ id: String, in chatID: String, fromMe: Bool) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: Int64(id.count), threadId: chatID, timestamp: fixedNow.addingTimeInterval(-120),
            senderHandle: fromMe ? "+15550100199" : "+15550100111", isFromMe: fromMe, text: "Invented text"
        )
    }
}
