import Foundation
import SmithCore
@testable import CobbleMessages
import SQLite3
import Testing

@Suite("Messages Writes and Ownership Recovery")
struct MessagesWriteHostUnitTests {
    private func temporaryPaths() throws -> SecondaryMessagesPaths {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return SecondaryMessagesPaths(socketURL: directory.appendingPathComponent("s"),
                              stateURL: directory.appendingPathComponent("state"))
    }

    @Test(arguments: [false, true])
    func protectsPrimaryAndRecycledPID(recycled: Bool) throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.socketURL.deletingLastPathComponent()) }
        let stale = SecondaryMessagesProcessIdentity(pid: 3100, startTimeEpochSeconds: 20,
                                                 isSecondaryMessagesInstance: true)
        let runtime = FixtureSecondaryMessagesRuntime(processes: [
            SecondaryMessagesProcessIdentity(pid: 3100, startTimeEpochSeconds: recycled ? 23 : 20,
                                     isSecondaryMessagesInstance: recycled)
        ])
        try JSONEncoder().encode(SecondaryMessagesStateRecord(hostPid: 1, secondaryMessages: stale, updatedAt: "old"))
            .write(to: paths.stateURL)
        try paths.recoverState(runtime: runtime)
        #expect(runtime.terminatedPIDs.isEmpty)
    }

    @Test func unconfirmedCreationIsUnsafeToRetry() async throws {
        let service = MessagesWriteService(writeEngine: FixtureMessagesWriteEngine(),
                                          readEngine: FixtureMessagesReadEngine(),
                                          runtime: FixtureSecondaryMessagesRuntime())
        let output = try await service.createConversation(.init(recipients: ["test@example.invalid"], text: "Hello"))
        #expect(output.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(output.results.first?.retrySafe == false)
        #expect(output.results.first?.warning == "create_thread_unconfirmed")
    }

    @Test func commandOverridesConfiguredPreviewAndCleanup() async throws {
        let target = "iMessage;-;user@example.invalid"
        let engine = FixtureMessagesWriteEngine(unreadByConversation: [target: true])
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [.init(id: target)]),
            runtime: FixtureSecondaryMessagesRuntime(),
            config: .init(messages: .init(autoMarkRead: false, defaultDryRun: true))
        )
        #expect(try await service.send(.init(target: target, texts: ["Preview"])).outcome.dryRun == true)
        #expect(engine.sendCalls.isEmpty)
        let sent = try await service.send(.init(target: target, texts: ["First"], dryRun: false))
        #expect(sent.resolvedExitCode == .success && engine.readReceiptCalls.isEmpty)
        let cleanup = try await service.send(.init(target: target, texts: ["Next"], dryRun: false, markRead: true))
        #expect(cleanup.results.first?.markedRead == true && engine.readReceiptCalls == [target])
    }

    @Test func changedLatestVerifiesExistingConversationAndCleansUnread() async throws {
        let chat = "existing"
        let engine = FixtureMessagesWriteEngine(
            unreadByConversation: [chat: true],
            matchingSnapshotsQueue: [[.init(conversationId: chat, latestMessageId: "old")],
                                     [.init(conversationId: chat, latestMessageId: "new")]]
        )
        let service = MessagesWriteService(writeEngine: engine, readEngine: FixtureMessagesReadEngine(),
                                          runtime: FixtureSecondaryMessagesRuntime())
        let result = try await service.createConversation(.init(recipients: ["user@example.invalid"], text: "Hello"))
        let receipt = try #require(result.results.first)
        #expect(result.resolvedExitCode == .success && receipt.status == "verified")
        #expect(receipt.created == false && receipt.sentMessageId == "new")
        #expect(receipt.markedRead == true && engine.readReceiptCalls == [chat])
    }

    @Test func readOnlyChatQueriesScopeAnchorUnreadAndParticipantSet() throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.socketURL.deletingLastPathComponent()) }
        var database: OpaquePointer?
        #expect(sqlite3_open(paths.stateURL.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let schema = """
        CREATE TABLE chat (guid TEXT);
        CREATE TABLE handle (id TEXT);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE message (guid TEXT, date INTEGER, text TEXT, handle_id INTEGER, is_from_me INTEGER,
                              is_read INTEGER, item_type INTEGER DEFAULT 0, is_finished INTEGER DEFAULT 1,
                              is_system_message INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        INSERT INTO chat VALUES ('group'), ('single');
        INSERT INTO handle VALUES ('FIRST@example.invalid'), ('second@example.invalid');
        INSERT INTO chat_handle_join VALUES (1,1), (1,2), (2,1);
        INSERT INTO message(guid,date,text,handle_id,is_from_me,is_read) VALUES
          ('anchor',100,'First',1,0,1), ('incoming',200,'Next',2,0,0), ('outgoing',300,'Sent',0,1,1),
          ('elsewhere',400,'Other',1,0,1);
        INSERT INTO chat_message_join VALUES (1,1,100), (1,2,200), (1,3,300), (2,4,400);
        """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
        let store = SQLiteChatStore(databaseURL: paths.stateURL)
        #expect(try store.isConversationUnread(conversationId: "group"))
        #expect(try !store.isConversationUnread(conversationId: "single"))
        let incoming = try store.newestIncomingMessages(conversationId: "group", afterMessageId: "anchor")
        #expect(incoming.map(\.id) == ["incoming"])
        #expect(incoming.first?.sender == "second@example.invalid")
        let handles: Set<String> = ["first@example.invalid", "second@example.invalid"]
        let groups = try store.matchingConversations(normalizedHandles: handles)
        #expect(groups == [.init(conversationId: "group", latestMessageId: "outgoing")])
    }
}
