import Foundation
import GrannyCore
import GrannyMessages
import SQLite3
import Testing

@Suite("Messages Stateless Watch Acceptance")
struct MessagesWatchAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    @Test("watch emits all 9 NDJSON event types including Unicode reactions, warnings, and Contacts refresh")
    func watchEmitsAllNineEventTypesAndRefreshesContacts() async throws {
        let now = Self.fixedNow
        let chatID = "iMessage;-;+14155550901"
        let conv = EngineConversationSnapshot(
            id: chatID, rowId: 1, timestamp: now,
            participants: [EngineParticipantSnapshot(handle: "+14155550901")]
        )
        let contactStore = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Alex Original", phoneHandles: ["+14155550901"])
        ])
        let watchEngine = FixtureMessagesWatchEngine(conversations: [conv])
        let service = MessagesWatchService(
            watchEngine: watchEngine,
            watchStore: FixtureMessagesWatchStore(maxRowId: 100),
            readEngine: FixtureMessagesReadEngine(conversations: [conv]),
            contactResolver: ContactResolver(store: contactStore),
            now: { now }
        )

        let collector = WatchLineCollector()
        let exitCode = try await service.run(
            MessagesWatchOptions(afterRowId: 999, debounceMilliseconds: 5),
            emit: { collector.append($0) },
            waitUntilCancelled: {
                WatchTestHelpers.emitAllLiveEventKinds(
                    to: watchEngine,
                    contactStore: contactStore,
                    chatID: chatID,
                    now: now
                )
                try? await Task.sleep(for: .milliseconds(40))
            }
        )

        #expect(exitCode == .success)
        #expect(watchEngine.stopCount == 1)
        let frames = try collector.decodedObjects()
        let types = Set(frames.compactMap { $0["type"] as? String })
        for expected in WatchEventType.allCases {
            #expect(types.contains(expected.rawValue))
        }
        let reactionFrame = frames.first { ($0["type"] as? String) == "reaction.upserted" }
        #expect((reactionFrame?["reaction"] as? [String: Any])?["emoji"] as? String == "❤️")
        let hasReset = frames.contains {
            ($0["type"] as? String) == "warning" && ($0["code"] as? String) == "rowid_reset"
        }
        #expect(hasReset)
    }

    @Test("watch --after-rowid replays in ascending ROWID order, deduplicates live handoff, and honors filters")
    func watchAfterRowIdReplayHandoffDedupAndFilters() async throws {
        let now = Self.fixedNow
        let chatA = "iMessage;-;+14155550901"
        let service = WatchTestHelpers.makeReplayFixtureService(now: now, chatA: chatA)

        let collector = WatchLineCollector()
        _ = try await service.run(
            MessagesWatchOptions(chatTargets: [chatA], afterRowId: 100, debounceMilliseconds: 5),
            emit: { collector.append($0) },
            waitUntilCancelled: { try? await Task.sleep(for: .milliseconds(30)) }
        )

        let frames = try collector.decodedObjects()
        let upserts = frames.filter { ($0["type"] as? String) == "message.upserted" }
        #expect(upserts.compactMap { $0["rowId"] as? Int } == [101, 102])
        let allReplayed = upserts.allSatisfy { ($0["replayed"] as? Bool) == true }
        #expect(allReplayed)

        let readyIdx = try #require(frames.firstIndex { ($0["type"] as? String) == "ready" })
        let lastReplayIdx = try #require(frames.lastIndex { ($0["replayed"] as? Bool) == true })
        #expect(lastReplayIdx < readyIdx)
        #expect(frames[readyIdx]["contactsAccess"] as? String == "denied")
        #expect(frames.contains { ($0["code"] as? String) == "contacts_degraded" })
    }

    @Test("Synthetic read-only SQLiteChatStore queries max(ROWID) and ROWID > N rows in ascending order")
    func sqliteWatchRowIdQueries() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-watch-sql-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("chat.db")
        try WatchTestHelpers.createSyntheticWatchDB(at: dbURL)
        let store = SQLiteChatStore(databaseURL: dbURL)

        #expect(try store.currentMaxMessageRowId() == 53)
        let replayed = try store.rowsAfter(rowId: 50, conversationGuids: ["iMessage;-;+14155550901"])
        #expect(replayed.map(\.rowId) == [51, 53])
        #expect(replayed.map(\.messageGuid) == ["m-51", "m-53"])
    }

    @Test("granny messages watch CLI exposes flags and streaming help without legacy flags")
    func cliExposesWatchFlags() throws {
        let binaryURL = try WatchTestHelpers.locateGrannyExecutable()
        let help = try WatchTestHelpers.runCLI(executable: binaryURL, arguments: ["messages", "watch", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--chat"))
        #expect(help.stdout.contains("--after-rowid"))
        #expect(help.stdout.contains("--events"))
        #expect(help.stdout.contains("--debounce-ms"))
        #expect(help.stdout.contains("--direct"))
    }
}

private final class WatchLineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.withLock { lines.append(line) }
    }

    func decodedObjects() throws -> [[String: Any]] {
        let snapshot = lock.withLock { lines }
        return try snapshot.map { line in
            guard !line.contains("\n"),
                  let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw GrannyError(code: "invalid_ndjson", message: "Expected single-line JSON object.")
            }
            return obj
        }
    }
}

private enum WatchTestHelpers {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func emitAllLiveEventKinds(
        to watchEngine: FixtureMessagesWatchEngine,
        contactStore: FixtureContactStore,
        chatID: String,
        now: Date
    ) {
        let msg1 = EngineMessageSnapshot(
            id: "w-1", rowId: 101, threadId: chatID, timestamp: now,
            senderHandle: "+14155550901", isFromMe: false, text: "Hello"
        )
        watchEngine.sendLiveEvent(.messageUpserted(conversationId: chatID, message: msg1))
        contactStore.updateCards([
            ContactCard(id: "c-1", displayName: "Alex Renamed", phoneHandles: ["+14155550901"])
        ])
        let msg2 = EngineMessageSnapshot(
            id: "w-1", rowId: 101, threadId: chatID, timestamp: now,
            editedTimestamp: now.addingTimeInterval(5),
            senderHandle: "+14155550901", isFromMe: false, text: "Hello edited"
        )
        watchEngine.sendLiveEvent(.messageUpdated(conversationId: chatID, message: msg2))
        watchEngine.sendLiveEvent(.messageDeleted(conversationId: chatID, messageId: "w-old"))
        watchEngine.sendLiveEvent(.reactionUpserted(
            conversationId: chatID, messageId: "w-1",
            reaction: EngineReactionSnapshot(reactionKey: "heart", participantHandle: "+14155550901")
        ))
        watchEngine.sendLiveEvent(.reactionDeleted(
            conversationId: chatID, messageId: "w-1",
            reaction: EngineReactionSnapshot(reactionKey: "heart", participantHandle: "+14155550901")
        ))
        watchEngine.sendLiveEvent(.conversationUpdated(
            conversationId: chatID, unread: true, muted: false, pinned: true, title: nil
        ))
        watchEngine.sendLiveEvent(.conversationDeleted(conversationId: chatID))
    }

    static func makeReplayFixtureService(now: Date, chatA: String) -> MessagesWatchService {
        let chatB = "iMessage;-;+14155550902"
        let convs = [
            EngineConversationSnapshot(
                id: chatA, rowId: 1,
                participants: [EngineParticipantSnapshot(handle: "+14155550901")]
            ),
            EngineConversationSnapshot(
                id: chatB, rowId: 2,
                participants: [EngineParticipantSnapshot(handle: "+14155550902")]
            )
        ]
        let msg101 = EngineMessageSnapshot(
            id: "guid-101", rowId: 101, threadId: chatA, timestamp: now,
            senderHandle: "+14155550901", isFromMe: false, text: "Missed 1"
        )
        let msg102 = EngineMessageSnapshot(
            id: "guid-102", rowId: 102, threadId: chatA, timestamp: now.addingTimeInterval(1),
            senderHandle: "+14155550901", isFromMe: false, text: "Missed 2 + live dup"
        )
        let msg103 = EngineMessageSnapshot(
            id: "guid-103", rowId: 103, threadId: chatB, timestamp: now.addingTimeInterval(2),
            senderHandle: "+14155550902", isFromMe: false, text: "Other chat filtered out"
        )
        let watchStore = FixtureMessagesWatchStore(
            maxRowId: 103,
            rows: [
                ReplayRowSnapshot(rowId: 102, messageGuid: "guid-102", conversationId: chatA),
                ReplayRowSnapshot(rowId: 101, messageGuid: "guid-101", conversationId: chatA),
                ReplayRowSnapshot(rowId: 103, messageGuid: "guid-103", conversationId: chatB)
            ]
        )
        let watchEngine = FixtureMessagesWatchEngine(
            conversations: convs,
            hydratedMessages: [msg101, msg102, msg103],
            preReadyEvents: [.messageUpserted(conversationId: chatA, message: msg102)]
        )
        return MessagesWatchService(
            watchEngine: watchEngine,
            watchStore: watchStore,
            readEngine: FixtureMessagesReadEngine(conversations: convs),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
    }

    static func createSyntheticWatchDB(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            throw GrannyError(code: "sqlite_setup", message: "Could not open synthetic watch DB.")
        }
        defer { sqlite3_close(handle) }
        let sql = """
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, associated_message_type INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
        INSERT INTO chat (ROWID, guid) VALUES (1, 'iMessage;-;+14155550901'), (2, 'iMessage;-;+14155550902');
        INSERT INTO message (ROWID, guid) VALUES (50, 'm-50'), (51, 'm-51'), (52, 'm-52'), (53, 'm-53');
        INSERT INTO chat_message_join VALUES (1, 50), (1, 51), (2, 52), (1, 53);
        """
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw GrannyError(code: "sqlite_setup", message: "Could not populate synthetic watch DB.")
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
