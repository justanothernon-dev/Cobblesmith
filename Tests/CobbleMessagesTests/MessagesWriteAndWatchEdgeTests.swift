import Darwin
import Foundation
import PlatformSDK
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import SQLite3
import Testing

@Suite("Messages write and watch edge cases")
struct MessagesWriteAndWatchEdgeTests {
    @Test("S-12: new to a unique existing 1:1 DM is a verified send, never a creation")
    func newOnExistingSingleChatRoutesThroughVerifiedSend() async throws {
        let chatID = "iMessage;-;recipient@example.invalid"
        let noChange = FixtureMessagesWriteEngine(
            sendOutcomes: [.uncertain(warning: "send_unconfirmed", detail: "No readback")],
            createThreadOutcome: .conversation(conversationId: chatID, sentMessageId: nil),
            matchingSnapshotsQueue: [[.init(conversationId: chatID, latestMessageId: "old-out")]]
        )
        let unconfirmedService = MessagesWriteService(
            writeEngine: noChange, readEngine: FixtureMessagesReadEngine(), isScreenLocked: { false }
        )
        let unconfirmed = try await unconfirmedService.createConversation(
            .init(recipients: ["recipient@example.invalid"], text: "Hello")
        )
        #expect(unconfirmed.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(unconfirmed.results.first?.status == "uncertain")
        #expect(unconfirmed.results.first?.retrySafe == false)
        #expect(unconfirmed.results.first?.nextCommand == "cobble messages thread '\(chatID)'")
        #expect(noChange.sendCalls.map(\.conversationId) == [chatID])

        let confirmedEngine = FixtureMessagesWriteEngine(
            createThreadOutcome: .conversation(conversationId: chatID, sentMessageId: nil),
            matchingSnapshotsQueue: [[.init(conversationId: chatID, latestMessageId: "old-out")]]
        )
        let confirmedService = MessagesWriteService(
            writeEngine: confirmedEngine, readEngine: FixtureMessagesReadEngine(),
            isScreenLocked: { false }
        )
        let confirmed = try await confirmedService.createConversation(
            .init(recipients: ["recipient@example.invalid"], text: "Hello")
        )
        #expect(confirmed.resolvedExitCode == .success)
        #expect(confirmed.results.first?.status == "verified")
        #expect(confirmed.results.first?.sentMessageId == "sent-1")
        #expect(confirmed.results.first?.created == false)
        #expect(confirmedEngine.sendCalls.map(\.text) == ["Hello"])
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
        let snapshots = try store.matchingConversations(
            normalizedHandles: ["peer@example.invalid"], normalize: { $0.lowercased() }
        )
        #expect(snapshots == [.init(conversationId: "iMessage;-;peer@example.invalid", latestMessageId: "out-1")])
    }

    private static let watchChat = "iMessage;-;+12025550101"

    @Test("Reaction removals pair with same-batch typed removals once; unreadable unpaired IDs warn")
    func batchCorrelatedReactionRemoval() async {
        let target = "p:0/invented-target"
        let typed = LiveBeeperMessagesWatchEngine.TypedReactionRemoval(
            threadID: Self.watchChat, targetMessageID: target, participantID: "+14155550911", reactionKey: "😂",
            isEmoji: true
        )
        var removals = [typed]
        let paired = LiveBeeperMessagesWatchEngine.removedReaction(
            "+14155550911😂", threadID: Self.watchChat, messageID: target, removals: &removals
        )
        #expect(paired == EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550911", isEmoji: true))
        #expect(removals.isEmpty)
        // A second ID with the same tuple finds no typed removal left and falls back to parsing.
        let again = LiveBeeperMessagesWatchEngine.removedReaction(
            "+14155550911like", threadID: Self.watchChat, messageID: target, removals: &removals
        )
        #expect(again == EngineReactionSnapshot(reactionKey: "like", participantHandle: "+14155550911"))
        // A typed removal for another Message never pairs.
        var other = [typed]
        _ = LiveBeeperMessagesWatchEngine.removedReaction(
            "+14155550911😂", threadID: Self.watchChat, messageID: "p:0/other", removals: &other
        )
        #expect(other.count == 1)

        let engine = LiveBeeperMessagesWatchEngine()
        let warnings = WatchWarningBox()
        let events = await engine.map(batch: [
            .deleteMessageReactions(threadID: Self.watchChat, messageID: target,
                                    ids: ["+14155550911", "", "+14155550911dislike"])
        ], onWarning: { warnings.append($0, $1) })
        #expect(events == [.reactionDeleted(
            conversationId: Self.watchChat, messageId: target,
            reaction: EngineReactionSnapshot(reactionKey: "dislike", participantHandle: "+14155550911")
        )])
        #expect(warnings.all == ["unkeyed_reaction_removal", "unkeyed_reaction_removal"])
    }

    @Test("A typed removal Message in the same callback batch supplies the exact key and is consumed once")
    func typedRemovalFromUpsertBatch() async {
        let target = "p:0/invented-target"
        let action = PlatformSDK.PartialMessageReactionAction(
            messageID: target, id: nil, reactionKey: "question", imgURL: nil, participantID: "alex@example.invalid",
            emoji: false
        )
        let removal = PlatformSDK.Message(
            id: "invented-removal-row", timestamp: 1, senderID: "alex@example.invalid", text: nil,
            linkedMessageID: target, action: .messageReactionDeleted(action)
        )
        let engine = LiveBeeperMessagesWatchEngine()
        let events = await engine.map(batch: [
            .upsertMessages(threadID: Self.watchChat, messages: [removal]),
            .deleteMessageReactions(threadID: Self.watchChat, messageID: target,
                                    ids: ["alex@example.invalidquestion", "alex@example.invalidquestion"])
        ])
        let removed = EngineReactionSnapshot(reactionKey: "question", participantHandle: "alex@example.invalid")
        #expect(events == [
            .reactionDeleted(conversationId: Self.watchChat, messageId: target, reaction: removed),
            .reactionDeleted(conversationId: Self.watchChat, messageId: target, reaction: removed)
        ])
    }

    @Test("Live upserts load row IDs by bare GUID for ordinary and multipart IDs in one lookup")
    func bareGuidRowIds() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-watch-rowid-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("chat.db")
        try execSQL(database, """
            CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT);
            INSERT INTO message (ROWID, guid) VALUES (51, 'G-51'), (52, 'G-52');
            """)
        let engine = LiveBeeperMessagesWatchEngine(chatStore: SQLiteChatStore(databaseURL: database))
        let messages = ["G-51", "G-52", "G-52_1", "G-missing"].map {
            PlatformSDK.Message(id: $0, timestamp: 1, senderID: "alex@example.invalid", text: "Invented")
        }
        let warnings = WatchWarningBox()
        let events = await engine.map(
            batch: [.upsertMessages(threadID: Self.watchChat, messages: messages)],
            onWarning: { warnings.append($0, $1) }
        )
        let rowIds = events.compactMap { event -> Int64? in
            guard case let .messageUpserted(_, message) = event else { return nil }
            return message.rowId
        }
        #expect(rowIds == [51, 52, 52, 0])
        #expect(warnings.all == ["rowid_lookup_failed"])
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
        #expect(emptyOut.extras.contactsAccess == "denied")
    }
}

extension MessagesWriteAndWatchEdgeTests {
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
        let ext = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)],
                                              messagesByConversation: [chatID: parts]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
        let page1 = try await ext.thread(.init(target: chatID, lines: 1))
        let page2 = try await ext.thread(.init(target: chatID, lines: 1, cursor: page1.outcome.nextCursor))
        let page3 = try await ext.thread(.init(target: chatID, lines: 1, cursor: page2.outcome.nextCursor))
        let ids = [page1, page2, page3].flatMap { $0.results.flatMap(\.turns).flatMap(\.messages).map(\.id) }
        #expect(ids == ["M-1_1", "M-1", "M-1_-1"])
        #expect(page3.outcome.nextCursor == nil)

        // Extreme future/past dates clamp instead of overflowing Int64 nanoseconds.
        let farFuture = try MessagesTimeParser.parse("2500-01-01", now: now)
        let farPast = try MessagesTimeParser.parse("1600-01-01", now: now)
        #expect(MessagesFormatting.cocoaNanoseconds(farFuture, rounding: .up) == Int64.max)
        #expect(MessagesFormatting.cocoaNanoseconds(farPast, rounding: .down) == Int64.min)

        let removed = LiveBeeperMessagesWatchEngine.reaction(fromID: "+12025550101sticker")
        #expect(removed?.participantHandle == "+12025550101" && removed?.reactionKey == "sticker")
        #expect(removed.map { MessagesFormatting.emoji(forReactionKey: $0.reactionKey, isEmoji: $0.isEmoji) } == "🖼️")

        // Mid-batch permission loss preserves item 1 verified receipt and marks item 2 not_sent.
        let permEngine = SecondItemPermissionErrorWriteEngine()
        let writeSvc = MessagesWriteService(
            writeEngine: permEngine,
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)]),
            isScreenLocked: { false }
        )
        let batch = try await writeSvc.send(.init(target: chatID, texts: ["One", "Two"]))
        #expect(batch.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(batch.results.map(\.status) == ["verified", "not_sent"])
        #expect(batch.results[0].sentMessageId == "sent-first")
        #expect(batch.results[1].retrySafe == true && batch.results[1].warning == "accessibility_permission_required")
    }

    @Test func sipGuardsDryRunMessageValidationStickerEmojiWhoError() async throws {
        let chatID = "iMessage;-;peer@example.invalid"
        let stickerErr = #expect(throws: SmithError.self) {
            _ = try MessagesWriteService.reactionKey("sticker")
        }
        #expect(stickerErr?.code == "unsupported_sip_on" && stickerErr?.exitCode == .usageError)
        #expect(MessagesFormatting.emoji(forReactionKey: "sticker", isEmoji: false) == "🖼️")

        let engine = FixtureMessagesWriteEngine()
        let readEngine = FixtureMessagesReadEngine(conversations: [.init(id: chatID)])
        let writes = MessagesWriteService(
            writeEngine: engine, readEngine: readEngine, isScreenLocked: { false }
        )
        let missing = await #expect(throws: SmithError.self) {
            _ = try await writes.react(.init(target: chatID, messageId: "nope", reaction: "heart"))
        }
        #expect(missing?.code == "message_not_found" && missing?.exitCode == .notFound)

        let err = ConversationInlineError(code: "messages_load_failed", message: "boom")
        let whoSvc = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [
                .init(id: chatID, participants: [.init(handle: "peer@example.invalid")], loadError: err)
            ]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let whoOut = try await whoSvc.who(query: "peer@example.invalid")
        #expect(whoOut.results.first?.error == err && whoOut.resolvedExitCode == .success)

    }

    @Test func cliRejectsStickerReactionAccountOnEditAndHidesThreadAlias() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let binary = root.appendingPathComponent(".build/debug/cobble")
        for args in [
            ["messages", "react", "sample", "--message", "m1", "--reaction", "sticker", "--direct"],
            ["messages", "edit", "sample", "--message", "m1", "--text", "hi", "--account", "alt", "--direct"],
            ["messages", "mark-read", "sample", "--account", "alt", "--direct"]
        ] {
            let result = try await TestProcess.run(executable: binary, arguments: args)
            #expect(result.exitCode == 2, "\(args)")
            let err = try JSONDecoder().decode(SmithErrorEnvelope.self, from: Data(result.stdout.utf8)).error
            #expect(err.code == "unsupported_sip_on" && !err.retrySafe)
        }
        let help = try await TestProcess.run(executable: binary, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0 && !help.stdout.contains("messages-thread"))
    }
}

private final class SecondItemPermissionErrorWriteEngine: MessagesWriteEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    func sendMessage(conversationId: String, text: String?, filePath: String?, quotedMessageId: String?)
        async throws -> EngineSendOutcome {
        let count = lock.withLock { calls += 1; return calls }
        if count == 1 { return .verified(messageId: "sent-first") }
        throw SmithError(
            code: "accessibility_permission_required",
            message: "Accessibility revoked.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "accessibility",
            retrySafe: true
        )
    }

    func createThread(handles: [String], text: String) async throws -> EngineCreateThreadOutcome { .acceptedWithoutId }
    func sendReadReceipt(conversationId: String) async throws {}
    func readObservation(conversationId: String) async throws -> ConversationReadObservation { .read }
    func newestIncomingMessages(conversationId: String, afterMessageId: String)
        async throws -> [SmithErrorMessagePreview] { [] }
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
    FileManager.default.temporaryDirectory.appendingPathComponent("cobble-fix-\(UUID().uuidString).sqlite")
}

private func execSQL(_ url: URL, _ sql: String) throws {
    var database: OpaquePointer?
    try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
    defer { sqlite3_close(database) }
    try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
}

private final class WatchWarningBox: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String] = []

    var all: [String] { lock.withLock { codes } }

    func append(_ code: String, _ message: String) {
        _ = message
        lock.withLock { codes.append(code) }
    }
}
