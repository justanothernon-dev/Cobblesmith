import Darwin
import Foundation
import GrannyCore
@testable import GrannyMessages
import SQLite3
import Testing

@Suite("Messages Round 1 Review Fixes")
struct MessagesReviewFixesUnitTests {
    @Test func newOnExistingSingleChatRequiresOutgoingReadback() async throws {
        let chatID = "iMessage;-;recipient@example.invalid"
        let noChange = FixtureMessagesWriteEngine(
            createThreadOutcome: .conversation(conversationId: chatID, sentMessageId: nil),
            matchingSnapshotsQueue: [
                [.init(conversationId: chatID, latestMessageId: "old-out")],
                [.init(conversationId: chatID, latestMessageId: "old-out")]
            ]
        )
        let unconfirmedService = MessagesWriteService(
            writeEngine: noChange, readEngine: FixtureMessagesReadEngine(), runtime: FixtureWriteHostRuntime()
        )
        let unconfirmed = try await unconfirmedService.createConversation(
            .init(recipients: ["recipient@example.invalid"], text: "Hello")
        )
        #expect(unconfirmed.exitCode == .runtimeOrUncertainFailure)
        #expect(unconfirmed.results.first?.status == "uncertain")
        #expect(unconfirmed.results.first?.retrySafe == false)
        #expect(unconfirmed.results.first?.nextCommand == "granny messages thread '\(chatID)'")

        let confirmedEngine = FixtureMessagesWriteEngine(
            createThreadOutcome: .conversation(conversationId: chatID, sentMessageId: nil),
            matchingSnapshotsQueue: [
                [.init(conversationId: chatID, latestMessageId: "old-out")],
                [.init(conversationId: chatID, latestMessageId: "new-out")]
            ]
        )
        let confirmedService = MessagesWriteService(
            writeEngine: confirmedEngine, readEngine: FixtureMessagesReadEngine(), runtime: FixtureWriteHostRuntime()
        )
        let confirmed = try await confirmedService.createConversation(
            .init(recipients: ["recipient@example.invalid"], text: "Hello")
        )
        #expect(confirmed.exitCode == .success)
        #expect(confirmed.results.first?.status == "verified")
        #expect(confirmed.results.first?.sentMessageId == "new-out")
        #expect(confirmed.results.first?.created == false)
    }

    @Test func matchingConversationsTracksOnlyOutgoingMessages() throws {
        let dbURL = try tempSQLiteURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }
        try execSQL(dbURL, """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE handle (id TEXT);
            CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
            CREATE TABLE message (guid TEXT, date INTEGER, is_from_me INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
            INSERT INTO chat VALUES ('iMessage;-;peer@example.invalid');
            INSERT INTO handle VALUES ('peer@example.invalid');
            INSERT INTO chat_handle_join VALUES (1, 1);
            INSERT INTO message VALUES ('out-1', 100, 1), ('in-2', 200, 0);
            INSERT INTO chat_message_join VALUES (1, 1, 100), (1, 2, 200);
            """)
        let store = SQLiteChatStore(databaseURL: dbURL)
        let snapshots = try store.matchingConversations(normalizedHandles: ["peer@example.invalid"])
        #expect(snapshots == [.init(conversationId: "iMessage;-;peer@example.invalid", latestMessageId: "out-1")])
    }

    @Test func failedDisposePreservesStateFileAndReturnsErrorOnStopHost() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wh-disp-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = WriteHostPaths(
            socketURL: dir.appendingPathComponent("s"),
            stateURL: dir.appendingPathComponent("state.json")
        )
        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(),
            onDisposeThrowing: { throw POSIXError(.EBUSY) },
            handler: { _ in .init(exitCode: 0, stdout: "{}") }
        )
        try server.start()
        let client = MessagesWriteHostClient(paths: paths)
        let error = await #expect(throws: GrannyError.self) { _ = try await client.stopHostAsync() }
        #expect(error?.code == "write_host_dispose_failed")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
        #expect(FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test func postDispatchSocketEOFThrowsDisconnectError() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wh-eof-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockURL = dir.appendingPathComponent("s")
        let paths = WriteHostPaths(socketURL: sockURL, stateURL: dir.appendingPathComponent("state.json"))
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(sock >= 0)
        defer { close(sock) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let pathBytes = sockURL.path.utf8CString
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: pathBytes.map { UInt8(bitPattern: $0) }) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(sock, 1) == 0)
        let accepted = DispatchQueue(label: "test.eof")
        accepted.async {
            let client = Darwin.accept(sock, nil, nil)
            if client >= 0 {
                var buf = [UInt8](repeating: 0, count: 512)
                _ = Darwin.read(client, &buf, buf.count)
                close(client)
            }
        }
        let client = MessagesWriteHostClient(paths: paths)
        await #expect(throws: WriteHostPostDispatchDisconnectError.self) {
            _ = try await client.sendAsync(WriteHostWireRequest(action: "send", payload: Data("{}".utf8)))
        }
    }

    @Test func watchMultipartRowIdNonTapbackReplayAndCheckpointPreservation() async throws {
        let dbURL = try tempSQLiteURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }
        try execSQL(dbURL, """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE message (guid TEXT, associated_message_type INTEGER DEFAULT 0);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            INSERT INTO chat VALUES ('c1');
            INSERT INTO message VALUES ('G-1', 0), ('G-2', 1000), ('G-3', 2000), ('G-4', 3007);
            INSERT INTO chat_message_join VALUES (1, 1), (1, 2), (1, 3), (1, 4);
            """)
        let store = SQLiteChatStore(databaseURL: dbURL)
        #expect(try store.messageRowId(guid: "G-1_2") == 1)
        let rows = try store.rowsAfter(rowId: 0, conversationGuids: nil)
        #expect(rows.map(\.messageGuid) == ["G-1", "G-2"])

        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let okMsg = EngineMessageSnapshot(
            id: "G-1", rowId: 1, threadId: "c1", timestamp: now,
            senderHandle: "+12025550101", isFromMe: false, text: "First"
        )
        let watchStore = FixtureMessagesWatchStore(
            maxRowId: 3,
            rows: [
                .init(rowId: 1, messageGuid: "G-1", conversationId: "c1"),
                .init(rowId: 2, messageGuid: "G-MISSING", conversationId: "c1"),
                .init(rowId: 3, messageGuid: "G-3", conversationId: "c1")
            ]
        )
        let service = MessagesWatchService(
            watchEngine: FixtureMessagesWatchEngine(hydratedMessages: [okMsg]),
            watchStore: watchStore,
            readEngine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
        let collector = LineCollector()
        let (readyStream, readyDone) = AsyncStream.makeStream(of: Void.self)
        let code = try await service.run(.init(afterRowId: 0), emit: { line in
            collector.append(line)
            if line.contains("\"type\":\"ready\"") { readyDone.finish() }
        }, waitUntilCancelled: {
            for await _ in readyStream {}
        })
        #expect(code == .success)
        let ready = try #require(collector.frames().first { ($0["type"] as? String) == "ready" })
        #expect((ready["highWaterRowId"] as? Int) == 1)
    }

    @Test func chatMetadataAndInternationalHandlesAndEmptyInboxContactsAccess() async throws {
        let dbURL = try tempSQLiteURL()
        defer { try? FileManager.default.removeItem(at: dbURL) }
        try execSQL(dbURL, """
            CREATE TABLE chat (guid TEXT, last_read_message_timestamp INTEGER DEFAULT 0);
            CREATE TABLE message (guid TEXT, date INTEGER, date_read INTEGER DEFAULT 0,
                is_from_me INTEGER, is_read INTEGER, item_type INTEGER DEFAULT 0,
                is_finished INTEGER DEFAULT 1, is_system_message INTEGER DEFAULT 0,
                associated_message_type INTEGER DEFAULT 0, date_edited INTEGER DEFAULT 0,
                date_retracted INTEGER DEFAULT 0);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
            INSERT INTO chat VALUES ('c-manual', 500), ('c-rxn-only', 0), ('c-rxn-plus-text', 0);
            INSERT INTO message VALUES
                ('m1', 400, 450, 0, 0, 0, 1, 0, 0, 123, 0),
                ('m2', 100, 0, 0, 1, 0, 1, 0, 0, 0, 0),
                ('m3', 200, 0, 0, 0, 0, 1, 0, 2001, 0, 0),
                ('m4', 100, 0, 0, 0, 0, 1, 0, 0, 0, 0),
                ('m5', 200, 0, 0, 0, 0, 1, 0, 2001, 0, 999);
            INSERT INTO chat_message_join VALUES
                (1, 1, 400), (2, 2, 100), (2, 3, 200), (3, 4, 100), (3, 5, 200);
            """)
        let store = SQLiteChatStore(databaseURL: dbURL)
        let meta = try store.chatMetadata(guids: ["c-manual", "c-rxn-only", "c-rxn-plus-text"])
        #expect(meta["c-manual"]?.isMarkedUnread == true)
        #expect(meta["c-rxn-only"]?.isReactionOnly == true)
        #expect(meta["c-rxn-plus-text"]?.isReactionOnly == false)
        let state1 = try store.messageMutationState(conversationId: "c-manual", messageGuid: "m1")
        #expect(state1.present && state1.dateEdited == 123 && state1.dateRetracted == 0)
        let state5 = try store.messageMutationState(conversationId: "c-rxn-plus-text", messageGuid: "m5")
        #expect(state5.present && state5.dateRetracted == 999)

        // Ofcom UK drama range (+44 1632 960xxx) vs unassignable NANP N=1 prefix (+1 163...) share last 10 digits.
        #expect(Set(MessagesHandle.keys("+441632960101")).isDisjoint(with: MessagesHandle.keys("+11632960101")))
        #expect(!Set(MessagesHandle.keys("(202) 555-0101")).isDisjoint(with: MessagesHandle.keys("+12025550101")))

        let emptyService = MessagesReadService(
            engine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied))
        )
        let emptyOut = try await emptyService.unread()
        #expect(emptyOut.meta.contactsAccess == "denied")
    }
}

extension MessagesReviewFixesUnitTests {
    @Test func multipartPaginationExtremeDatesStickerRemovalAndMidBatchPermission() async throws {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let chatID = "iMessage;-;peer@example.invalid"
        let parts = [
            EngineMessageSnapshot(id: "M-1_-1", rowId: 42, threadId: chatID, timestamp: now,
                                  senderHandle: "peer@example.invalid", isFromMe: false, text: "Subject"),
            EngineMessageSnapshot(id: "M-1", rowId: 42, threadId: chatID, timestamp: now,
                                  senderHandle: "peer@example.invalid", isFromMe: false, text: "Body"),
            EngineMessageSnapshot(id: "M-1_1", rowId: 42, threadId: chatID, timestamp: now,
                                  senderHandle: "peer@example.invalid", isFromMe: false, text: "Part 1")
        ]
        let ext = MessagesExtendedReadService(
            engine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)],
                                              messagesByConversation: [chatID: parts]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
        let page1 = try await ext.thread(.init(target: chatID, lines: 1))
        let page2 = try await ext.thread(.init(target: chatID, lines: 1, cursor: page1.meta.nextCursor))
        let page3 = try await ext.thread(.init(target: chatID, lines: 1, cursor: page2.meta.nextCursor))
        let ids = [page1, page2, page3].flatMap { $0.results.flatMap(\.turns).flatMap(\.messages).map(\.id) }
        #expect(ids == ["M-1_1", "M-1", "M-1_-1"])
        #expect(page3.meta.nextCursor == nil)

        // Extreme future/past dates clamp instead of overflowing Int64 nanoseconds.
        let farFuture = try MessagesTimeParser.parse("2500-01-01", now: now)
        let farPast = try MessagesTimeParser.parse("1600-01-01", now: now)
        #expect(MessagesFormatting.cocoaNanoseconds(farFuture, rounding: .up) == Int64.max)
        #expect(MessagesFormatting.cocoaNanoseconds(farPast, rounding: .down) == Int64.min)

        let removed = LiveBeeperMessagesWatchEngine.reaction(fromID: "+12025550101sticker")
        #expect(removed.participantHandle == "+12025550101" && removed.reactionKey == "sticker")
        #expect(MessagesFormatting.emoji(forReactionKey: removed.reactionKey, isEmoji: removed.isEmoji) == "🖼️")

        // Mid-batch permission loss preserves item 1 verified receipt and marks item 2 not_sent.
        let permEngine = SecondItemPermissionErrorWriteEngine()
        let writeSvc = MessagesWriteService(
            writeEngine: permEngine,
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)]),
            runtime: FixtureWriteHostRuntime()
        )
        let batch = try await writeSvc.send(.init(target: chatID, texts: ["One", "Two"]))
        #expect(batch.exitCode == .permissionOrGuardBlocked)
        #expect(batch.results.map(\.status) == ["verified", "not_sent"])
        #expect(batch.results[0].sentMessageId == "sent-first")
        #expect(batch.results[1].retrySafe == true && batch.results[1].warning == "accessibility_permission_required")

        // Primary-instance state file records primaryInstance == true and nil parentASN.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wh-primary-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = WriteHostPaths(socketURL: dir.appendingPathComponent("s"),
                                   stateURL: dir.appendingPathComponent("state.json"))
        try paths.recoverState(runtime: FixtureWriteHostRuntime(), primaryInstance: true)
        let saved = try JSONDecoder().decode(WriteHostStateRecord.self, from: Data(contentsOf: paths.stateURL))
        #expect(saved.primaryInstance == true && saved.hostApplicationSerialNumber == nil)
    }

    @Test func sipGuardsDryRunMessageValidationStickerEmojiWhoErrorAndContextPrecedence() async throws {
        let chatID = "iMessage;-;peer@example.invalid"
        let stickerErr = #expect(throws: GrannyError.self) {
            _ = try MessagesAdvancedWriteService.reactionKey("sticker")
        }
        #expect(stickerErr?.code == "unsupported_sip_on" && stickerErr?.exitCode == .usageError)
        #expect(MessagesFormatting.emoji(forReactionKey: "sticker", isEmoji: false) == "🖼️")

        let engine = FixtureMessagesAdvancedWriteEngine(messages: [])
        let readEngine = FixtureMessagesReadEngine(conversations: [.init(id: chatID)])
        let adv = MessagesAdvancedWriteService(
            writeEngine: engine, readEngine: readEngine, runtime: FixtureWriteHostRuntime()
        )
        let missing = await #expect(throws: GrannyError.self) {
            _ = try await adv.react(.init(target: chatID, messageId: "nope", reaction: "heart", dryRun: true))
        }
        #expect(missing?.code == "message_not_found" && missing?.exitCode == .notFound)

        let err = ConversationInlineError(code: "messages_load_failed", message: "boom")
        let whoSvc = MessagesExtendedReadService(
            engine: FixtureMessagesReadEngine(conversations: [
                .init(id: chatID, participants: [.init(handle: "peer@example.invalid")], loadError: err)
            ]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let whoOut = try await whoSvc.who(query: "peer@example.invalid")
        #expect(whoOut.results.first?.error == err && whoOut.exitCode == .runtimeOrUncertainFailure)

        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let window = try MessagesReadService.ReadWindow(
            options: MessagesReadOptions(since: "5d", contextSince: "1h"), now: now
        )
        #expect(window.lower == now.addingTimeInterval(-3600))
    }

    @Test func cliRejectsStickerReactionAccountOnEditAndHidesThreadAlias() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let binary = root.appendingPathComponent(".build/debug/granny")
        for args in [
            ["messages", "react", "sample", "--message", "m1", "--reaction", "sticker", "--direct"],
            ["messages", "edit", "sample", "--message", "m1", "--text", "hi", "--account", "alt", "--direct"],
            ["messages", "mark-read", "sample", "--account", "alt", "--direct"]
        ] {
            let result = try runCLI(binary: binary, args: args)
            #expect(result.exit == 2, "\(args)")
            let err = try JSONDecoder().decode(GrannyErrorEnvelope.self, from: Data(result.stdout.utf8)).error
            #expect(err.code == "unsupported_sip_on" && !err.retrySafe)
        }
        let help = try runCLI(binary: binary, args: ["messages", "--help"])
        #expect(help.exit == 0 && !help.stdout.contains("messages-thread"))
    }
}

private final class SecondItemPermissionErrorWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        let count = lock.withLock { calls += 1; return calls }
        if count == 1 { return .verified(messageId: "sent-first") }
        throw GrannyError(
            code: "accessibility_permission_required",
            message: "Accessibility revoked.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "accessibility",
            retrySafe: true
        )
    }

    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func isConversationUnread(conversationId: String) async throws -> Bool { false }
    func newestIncomingMessages(conversationId: String, afterMessageId: String)
        async throws -> [GrannyErrorMessagePreview] { [] }
    func matchingConversations(normalizedHandles: Set<String>)
        async throws -> [ParticipantConversationSnapshot] { [] }
    func dispose() async throws {}
}

private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    func frames() -> [[String: Any]] {
        lock.withLock {
            lines.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }
    }
}

private func tempSQLiteURL() throws -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("granny-fix-\(UUID().uuidString).sqlite")
}

private func execSQL(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
}

private func runCLI(binary: URL, args: [String]) throws -> (exit: Int32, stdout: String) {
    let process = Process()
    process.executableURL = binary
    process.arguments = args
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}
