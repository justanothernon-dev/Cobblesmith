import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

@Suite("Messages watch unit rules")
struct MessagesWatchUnitTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()
    private static let chatA = "iMessage;-;+14155550911"
    private static let chatB = "iMessage;-;+14155550912"
    private static let groupChat = "iMessage;+;chat-invented-group"

    @Test("A burst of Messages inside one debounce window is emitted whole and in order; patches merge")
    func debounceBurstKeepsEveryMessage() async throws {
        let engine = Self.engine()
        let frames = try await Self.run(engine: engine, options: MessagesWatchOptions(debounceMilliseconds: 250)) {
            for index in 1...60 {
                engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(index)))
                engine.sendLiveEvent(.conversationUpdated(
                    conversationId: Self.chatA, unread: index.isMultiple(of: 2), muted: nil, pinned: nil,
                    title: index == 1 ? "Invented title" : nil
                ))
            }
            engine.sendLiveEvent(.reactionUpserted(
                conversationId: Self.chatA, messageId: "burst-1",
                reaction: EngineReactionSnapshot(reactionKey: "laugh", participantHandle: "+14155550911")
            ))
        }
        let upserts = Self.frames(frames, ofType: "message.upserted")
        #expect(upserts.compactMap { $0["rowId"] as? Int } == Array(1...60))
        #expect(upserts.allSatisfy { $0["replayed"] == nil })
        #expect(Self.frames(frames, ofType: "reaction.upserted").count == 1)
        let patches = Self.frames(frames, ofType: "conversation.updated")
        #expect(patches.count == 1)
        // The merged patch keeps the newest value of each field and fields only an older patch set.
        #expect(patches.first?["unread"] as? Bool == true)
        #expect(patches.first?["title"] as? String == "Invented title")
    }

    @Test("A false patch value survives encoding and a zero debounce emits every patch")
    func zeroDebounceEmitsEachPatch() async throws {
        let engine = Self.engine()
        let frames = try await Self.run(engine: engine, options: MessagesWatchOptions(debounceMilliseconds: 0)) {
            for unread in [true, false] {
                engine.sendLiveEvent(.conversationUpdated(
                    conversationId: Self.chatA, unread: unread, muted: nil, pinned: nil, title: nil
                ))
            }
        }
        let patches = Self.frames(frames, ofType: "conversation.updated")
        #expect(patches.compactMap { $0["unread"] as? Bool } == [true, false])
    }

    @Test("--events keeps only the requested types plus ready and warning")
    func eventsFilter() async throws {
        let engine = Self.engine()
        let options = MessagesWatchOptions(
            afterRowId: 999,
            eventTypes: [.reactionUpserted, .messageDeleted],
            debounceMilliseconds: 5
        )
        let frames = try await Self.run(engine: engine, options: options) {
            engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(1)))
            engine.sendLiveEvent(.messageDeleted(conversationId: Self.chatA, messageId: "burst-1"))
            engine.sendLiveEvent(.reactionUpserted(
                conversationId: Self.chatA, messageId: "burst-1",
                reaction: EngineReactionSnapshot(reactionKey: "like", participantHandle: "+14155550911")
            ))
            engine.sendLiveEvent(.conversationUpdated(
                conversationId: Self.chatA, unread: true, muted: nil, pinned: nil, title: nil
            ))
            engine.sendLiveEvent(.conversationDeleted(conversationId: Self.chatA))
        }
        let types = frames.compactMap { $0["type"] as? String }
        #expect(types == ["warning", "ready", "message.deleted", "reaction.upserted"])
        #expect((frames.last?["reaction"] as? [String: Any])?["emoji"] as? String == "👍")
    }

    @Test("--events accepts comma-separated and repeated values and rejects unknown types with exit 2")
    func eventsParsing() throws {
        #expect(try MessagesWatchOptions.parseEventTypes([]) == nil)
        let parsed = try MessagesWatchOptions.parseEventTypes(["message.upserted, reaction.deleted", "ready"])
        #expect(parsed == [.messageUpserted, .reactionDeleted, .ready])
        let error = #expect(throws: SmithError.self) {
            _ = try MessagesWatchOptions.parseEventTypes(["message.upserted,message.typing"])
        }
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode == .usageError)
        #expect(error?.exitCode.rawValue == 2)
    }

    @Test("cobble messages watch exits 2 with a usage error for an unknown --events type or negative debounce")
    func cliRejectsInvalidFlags() async throws {
        for arguments in [["--events", "message.typing"], ["--debounce-ms", "-1"]] {
            let result = try await Self.runCLI(["messages", "watch", "--direct"] + arguments)
            #expect(result.exitCode == 2)
            let root = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
            #expect((root?["error"] as? [String: Any])?["code"] as? String == "usage_error")
        }
    }

    @Test("--after-rowid past the newest ROWID warns rowid_reset and replays nothing")
    func rowIdReset() async throws {
        let store = FixtureMessagesWatchStore(maxRowId: 40, rows: [
            ReplayRowSnapshot(rowId: 500, messageGuid: "burst-500", conversationId: Self.chatA)
        ])
        let engine = Self.engine(hydrated: [Self.message(500)])
        let options = MessagesWatchOptions(afterRowId: 400, debounceMilliseconds: 5)
        let frames = try await Self.run(engine: engine, store: store, options: options) {}
        #expect(frames.compactMap { $0["type"] as? String } == ["warning", "ready"])
        try #require(frames.count == 2)
        #expect(frames[0]["code"] as? String == "rowid_reset")
        #expect((frames[0]["message"] as? String)?.contains("restored or reset") == true)
        #expect(frames[1]["replayed"] as? Int == 0)
        #expect(frames[1]["highWaterRowId"] as? Int == 40)
        #expect(frames[1]["contactsAccess"] as? String == "granted")
        #expect(engine.stopCount == 1)
    }

    @Test("ready reads the Contacts grant directly without enumerating Contact Cards")
    func readyReadsContactsGrantDirectly() async throws {
        for status in [ContactsAccessStatus.granted, .denied] {
            let contacts = FixtureContactStore(status: status)
            let options = MessagesWatchOptions(debounceMilliseconds: 5)
            let frames = try await Self.run(engine: Self.engine(hydrated: []), options: options, contacts: contacts) {}
            let ready = try #require(frames.first { ($0["type"] as? String) == "ready" })
            #expect(ready["contactsAccess"] as? String == status.rawValue)
            let degraded = frames.contains { ($0["code"] as? String) == "contacts_degraded" }
            #expect(degraded == (status != .granted))
            #expect(contacts.enumerateCallCount == 0)
        }
    }

    @Test("Live arrivals of replayed Messages are dropped while new buffered and live Messages still arrive")
    func liveHandoffDeduplication() async throws {
        let store = FixtureMessagesWatchStore(maxRowId: 12, rows: [
            ReplayRowSnapshot(rowId: 11, messageGuid: "burst-11", conversationId: Self.chatA),
            ReplayRowSnapshot(rowId: 12, messageGuid: "burst-12", conversationId: Self.chatA)
        ])
        // Buffered before ready: a duplicate of replayed row 12, then row 13 that landed after the replay query.
        let engine = Self.engine(
            hydrated: [Self.message(11), Self.message(12)],
            preReady: [
                .messageUpserted(conversationId: Self.chatA, message: Self.message(12)),
                .messageUpserted(conversationId: Self.chatA, message: Self.message(13))
            ]
        )
        let options = MessagesWatchOptions(afterRowId: 10, debounceMilliseconds: 5)
        let frames = try await Self.run(engine: engine, store: store, options: options) {
            engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(11)))
            engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(14)))
            engine.sendLiveEvent(.messageUpdated(conversationId: Self.chatA, message: Self.message(12)))
        }
        let upserts = Self.frames(frames, ofType: "message.upserted")
        #expect(upserts.compactMap { $0["rowId"] as? Int } == [11, 12, 13, 14])
        #expect(upserts.map { $0["replayed"] as? Bool == true } == [true, true, false, false])
        let ready = try #require(frames.first { ($0["type"] as? String) == "ready" })
        #expect(ready["replayed"] as? Int == 2)
        #expect(ready["highWaterRowId"] as? Int == 12)
        // An edit of a replayed Message is new information, not a duplicate.
        #expect(Self.frames(frames, ofType: "message.updated").count == 1)
    }

    @Test("--chat resolves a Handle or Contact name, filters other Conversations, and rejects unknown targets")
    func chatTargets() async throws {
        for target in ["(415) 555-0911", "Avery Example"] {
            let engine = Self.engine()
            let options = MessagesWatchOptions(chatTargets: [target], debounceMilliseconds: 5)
            let frames = try await Self.run(engine: engine, options: options) {
                engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatB, message: Self.message(1)))
                engine.sendLiveEvent(.messageUpserted(conversationId: Self.groupChat, message: Self.message(2)))
                engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(3)))
            }
            let upserts = Self.frames(frames, ofType: "message.upserted")
            #expect(upserts.compactMap { $0["conversationId"] as? String } == [Self.chatA], "\(target)")
            let names = (upserts.first?["participants"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            #expect(names == ["Avery Example"])
        }
        let engine = Self.engine()
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.run(engine: engine, options: MessagesWatchOptions(chatTargets: ["+14155550999"])) {}
        }
        #expect(error?.exitCode == .notFound)
        #expect(engine.stopCount == 1)
    }

    // MARK: - Invented fixtures

    private static var conversations: [EngineConversationSnapshot] {
        let first = EngineParticipantSnapshot(handle: "+14155550911")
        let second = EngineParticipantSnapshot(handle: "+14155550912")
        return [
            EngineConversationSnapshot(id: chatA, rowId: 1, participants: [first]),
            EngineConversationSnapshot(id: chatB, rowId: 2, participants: [second]),
            EngineConversationSnapshot(id: groupChat, rowId: 3, type: "group", participants: [first, second])
        ]
    }

    private static func engine(
        hydrated: [EngineMessageSnapshot] = [],
        preReady: [EngineWatchEvent] = []
    ) -> FixtureMessagesWatchEngine {
        FixtureMessagesWatchEngine(conversations: conversations, hydratedMessages: hydrated, preReadyEvents: preReady)
    }

    private static func message(_ rowId: Int) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: "burst-\(rowId)", rowId: Int64(rowId), threadId: chatA,
            timestamp: fixedNow.addingTimeInterval(Double(rowId)),
            senderHandle: "+14155550911", isFromMe: false, text: "Invented text \(rowId)"
        )
    }

    /// Runs the service, sends `live` after `ready`, waits past the debounce window, and decodes every line.
    private static func run(
        engine: FixtureMessagesWatchEngine,
        store: FixtureMessagesWatchStore = FixtureMessagesWatchStore(maxRowId: 100),
        options: MessagesWatchOptions,
        contacts: FixtureContactStore = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Avery Example", phoneHandles: ["+14155550911"])
        ]),
        live: @escaping @Sendable () -> Void
    ) async throws -> [[String: Any]] {
        let now = fixedNow
        let service = MessagesWatchService(
            watchEngine: engine,
            watchStore: store,
            readEngine: FixtureMessagesReadEngine(conversations: conversations),
            contactResolver: ContactResolver(store: contacts),
            now: { now }
        )
        let lines = LineBox()
        let exitCode = try await service.run(options, emit: { lines.append($0) }, waitUntilCancelled: {
            live()
            try? await Task.sleep(for: .milliseconds(options.debounceMilliseconds * 3 + 20))
        })
        #expect(exitCode == .success)
        return try lines.all.map { line in
            #expect(!line.contains("\n"))
            return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
    }

    private static func frames(_ frames: [[String: Any]], ofType type: String) -> [[String: Any]] {
        frames.filter { ($0["type"] as? String) == type }
    }

    private static func runCLI(_ arguments: [String]) async throws -> TestProcessOutput {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [".build/arm64-apple-macosx/debug/cobble", ".build/debug/cobble"]
            .map { root.appendingPathComponent($0) }
        let binary = try #require(candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) })
        return try await TestProcess.run(executable: binary, arguments: arguments)
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }

    func append(_ line: String) {
        lock.withLock { lines.append(line) }
    }
}
