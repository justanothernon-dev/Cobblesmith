import Foundation
import GrannyCore
import GrannyMessages
import SQLite3
import Testing

@Suite("Warm Messages writes")
struct MessagesWriteHostUnitTests {
    private func temporaryPaths() throws -> WriteHostPaths {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("wh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return WriteHostPaths(socketURL: directory.appendingPathComponent("s"),
                              stateURL: directory.appendingPathComponent("state"))
    }

    @Test func idleExpiryDisposesOnceAndRemovesFiles() async throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.socketURL.deletingLastPathComponent()) }
        let engine = FixtureMessagesWriteEngine()
        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(), idleTimeoutSeconds: 1,
            onDispose: { try? await engine.dispose() }, handler: { _ in WriteHostWireResponse(exitCode: 0, stdout: "") }
        )
        try server.start()
        let deadline = ContinuousClock.now + .seconds(4)
        while FileManager.default.fileExists(atPath: paths.socketURL.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
        #expect(try await !MessagesWriteHostClient(paths: paths).stopHostAsync().wasRunning)
        await server.stop()
        #expect(engine.disposeCount == 1)
    }

    @Test(arguments: [false, true])
    func protectsPrimaryAndRecycledPID(recycled: Bool) async throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.socketURL.deletingLastPathComponent()) }
        let stale = WriteHostProcessIdentity(pid: 3100, startTimeEpochSeconds: 20, isSecondaryMessagesInstance: true)
        let runtime = FixtureWriteHostRuntime(processes: [
            WriteHostProcessIdentity(pid: 3100, startTimeEpochSeconds: recycled ? 23 : 20,
                                     isSecondaryMessagesInstance: recycled)
        ])
        try JSONEncoder().encode(WriteHostStateRecord(hostPid: 1, secondaryMessages: stale, updatedAt: "old"))
            .write(to: paths.stateURL)
        let server = MessagesWriteHostServer(paths: paths, runtime: runtime, onDispose: {}, handler: { _ in
            WriteHostWireResponse(exitCode: 0, stdout: "")
        })
        try server.start()
        await server.stop()
        #expect(runtime.terminatedPIDs.isEmpty)
    }

    @Test func unconfirmedCreationIsUnsafeToRetry() async throws {
        let service = MessagesWriteService(writeEngine: FixtureMessagesWriteEngine(),
                                          readEngine: FixtureMessagesReadEngine(), runtime: FixtureWriteHostRuntime())
        let output = try await service.createConversation(.init(recipients: ["test@example.invalid"], text: "Hello"))
        #expect(output.exitCode == .runtimeOrUncertainFailure)
        #expect(output.results.first?.retrySafe == false)
        #expect(output.results.first?.warning == "create_thread_unconfirmed")
    }

    @Test func commandOverridesConfiguredPreviewAndCleanup() async throws {
        let target = "iMessage;-;user@example.invalid"
        let engine = FixtureMessagesWriteEngine(unreadByConversation: [target: true])
        let service = MessagesWriteService(
            writeEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: [.init(id: target)]),
            runtime: FixtureWriteHostRuntime(), config: .init(messages: .init(autoMarkRead: false, defaultDryRun: true))
        )
        #expect(try await service.send(.init(target: target, texts: ["Preview"])).meta.dryRun)
        #expect(engine.sendCalls.isEmpty)
        let sent = try await service.send(.init(target: target, texts: ["First"], dryRun: false))
        #expect(sent.exitCode == .success && engine.readReceiptCalls.isEmpty)
        let cleanup = try await service.send(.init(target: target, texts: ["Next"], dryRun: false, markRead: true))
        #expect(cleanup.results.first?.markedRead == true && engine.readReceiptCalls == [target])
    }

    @Test func stopDrainsWriteAndSecondStarterLeavesSocketIntact() async throws {
        let paths = try temporaryPaths()
        defer { try? FileManager.default.removeItem(at: paths.socketURL.deletingLastPathComponent()) }
        let gate = AsyncStream<Void>.makeStream()
        let started = AsyncStream<Void>.makeStream()
        let engine = FixtureMessagesWriteEngine()
        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(),
            onDispose: { try? await engine.dispose() },
            handler: { _ in
                started.continuation.finish()
                for await _ in gate.stream {}
                return .init(exitCode: 0, stdout: "sent")
            }
        )
        try server.start()
        let contender = MessagesWriteHostServer(paths: paths, runtime: FixtureWriteHostRuntime(), onDispose: {},
                                               handler: { _ in .init(exitCode: 1, stdout: "unexpected") })
        #expect(throws: POSIXError.self) { try contender.start() }
        let client = MessagesWriteHostClient(paths: paths)
        let write = Task { try await client.sendAsync(.init(action: "send")) }
        for await _ in started.stream {}
        let stop = Task { try await client.stopHostAsync() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(engine.disposeCount == 0)
        gate.continuation.finish()
        #expect(try await write.value.stdout == "sent")
        #expect(try await stop.value.wasRunning)
        #expect(engine.disposeCount == 1)
    }

    @Test func changedLatestVerifiesExistingConversationAndCleansUnread() async throws {
        let chat = "existing"
        let engine = FixtureMessagesWriteEngine(
            unreadByConversation: [chat: true],
            matchingSnapshotsQueue: [[.init(conversationId: chat, latestMessageId: "old")],
                                     [.init(conversationId: chat, latestMessageId: "new")]]
        )
        let service = MessagesWriteService(writeEngine: engine, readEngine: FixtureMessagesReadEngine(),
                                          runtime: FixtureWriteHostRuntime())
        let result = try await service.createConversation(.init(recipients: ["user@example.invalid"], text: "Hello"))
        let receipt = try #require(result.results.first)
        #expect(result.exitCode == .success && receipt.status == "verified")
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
