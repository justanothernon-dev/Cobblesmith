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
        let options = MessagesWatchOptions(eventTypes: [.reactionUpserted, .messageDeleted], debounceMilliseconds: 5)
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
        #expect(types == ["ready", "message.deleted", "reaction.upserted"])
        #expect((frames.last?["reaction"] as? [String: Any])?["emoji"] as? String == "like")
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
            let result = try await TestCLI.run(TestCLI.executable(), ["messages", "watch", "--direct"] + arguments)
            #expect(result.exitCode == 2)
            let root = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
            #expect((root?["error"] as? [String: Any])?["code"] as? String == "usage_error")
        }
    }

    @Test("ready is the first line, carries no replay fields, and events from subscription time follow it in order")
    func readyFirstThenBufferedLiveEvents() async throws {
        let engine = Self.engine(preReady: [
            .messageUpserted(conversationId: Self.chatA, message: Self.message(1)),
            .messageUpserted(conversationId: Self.chatA, message: Self.message(2))
        ])
        let frames = try await Self.run(engine: engine, options: MessagesWatchOptions(debounceMilliseconds: 5)) {
            engine.sendLiveEvent(.messageUpserted(conversationId: Self.chatA, message: Self.message(3)))
        }
        let ready = try #require(frames.first)
        #expect(ready["type"] as? String == "ready")
        #expect(ready["highWaterRowId"] == nil && ready["replayed"] == nil)
        #expect(ready["contactsAccess"] as? String == "granted")
        #expect(Self.frames(frames, ofType: "message.upserted").compactMap { $0["rowId"] as? Int } == [1, 2, 3])
        #expect(engine.startCount == 1 && engine.stopCount == 1)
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
            let sender = (upserts.first?["message"] as? [String: Any])?["from"] as? [String: Any]
            #expect(sender?["name"] as? String == "Avery Example")
        }
        let engine = Self.engine()
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.run(engine: engine, options: MessagesWatchOptions(chatTargets: ["+14155550999"])) {}
        }
        #expect(error?.exitCode == .notFound)
        #expect(engine.startCount == 0 && engine.stopCount == 0)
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
        preReady: [EngineWatchEvent] = [],
        extra: [EngineConversationSnapshot] = []
    ) -> FixtureMessagesWatchEngine {
        FixtureMessagesWatchEngine(conversations: conversations + extra, hydratedMessages: hydrated,
                                   preReadyEvents: preReady)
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
        options: MessagesWatchOptions,
        contacts: FixtureContactStore = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Avery Example", phoneHandles: ["+14155550911"])
        ]),
        extraConversations: [EngineConversationSnapshot] = [],
        live: @escaping @Sendable () -> Void
    ) async throws -> [[String: Any]] {
        let now = fixedNow
        let service = MessagesWatchService(
            watchEngine: engine,
            readEngine: FixtureMessagesReadEngine(conversations: conversations + extraConversations),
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
}

// MARK: - S-09 live-only coverage

extension MessagesWatchUnitTests {
    @Test("--chat keeps every match: a shared group title and a Handle only in groups watch all of them, no exit 10")
    func chatTargetsMultiMatch() async throws {
        let crewA = "iMessage;+;chat-invented-crew-a"
        let crewB = "iMessage;+;chat-invented-crew-b"
        let handle = EngineParticipantSnapshot(handle: "+14155550913")
        let extra = [
            EngineConversationSnapshot(id: crewA, rowId: 4, type: "group", title: "Invented Crew",
                                       participants: [handle]),
            EngineConversationSnapshot(id: crewB, rowId: 5, type: "group", title: " invented crew ",
                                       participants: [handle])
        ]
        for target in ["Invented Crew", "+14155550913"] {
            let engine = Self.engine(extra: extra)
            let frames = try await Self.run(
                engine: engine, options: MessagesWatchOptions(chatTargets: [target], debounceMilliseconds: 0),
                extraConversations: extra
            ) {
                for chat in [Self.chatA, crewA, crewB] {
                    engine.sendLiveEvent(.messageDeleted(conversationId: chat, messageId: "m-\(chat)"))
                }
            }
            let chats = Self.frames(frames, ofType: "message.deleted").compactMap { $0["conversationId"] as? String }
            #expect(chats == [crewA, crewB], "\(target)")
        }
    }

    @Test("Read-state-only update patches are recognised before hydration; content or errored patches are not")
    func readStatePatchFilter() async {
        let readOnly: [[String: Any]] = [
            ["id": "m-1", "seen": true],
            ["id": "m-1", "isDelivered": true, "behavior": "silent", "isErrored": false]
        ]
        for patch in readOnly {
            #expect(LiveBeeperMessagesWatchEngine.isReadStateOnly(patch))
        }
        let changes: [[String: Any]] = [
            ["id": "m-1", "seen": true, "text": "Edited"],
            ["id": "m-1", "isErrored": true],
            ["id": "m-1", "editedTimestamp": 5],
            ["id": "m-1", "attachments": []],
            ["id": "m-1", "reactions": []]
        ]
        for patch in changes {
            #expect(!LiveBeeperMessagesWatchEngine.isReadStateOnly(patch))
        }
        let engine = LiveBeeperMessagesWatchEngine()
        let warnings = WarningBox()
        let events = await engine.map(
            .updateMessages(threadID: Self.chatA, patches: readOnly), onWarning: { warnings.append($0, $1) }
        )
        #expect(events.isEmpty && warnings.all.isEmpty)
    }

    @Test("A debounced update suspended in its participants lookup never emits after conversation.deleted")
    func debounceGenerationAcrossSuspendedParticipants() async throws {
        let engine = FixtureMessagesWatchEngine(conversations: Self.conversations, snapshotDelay: .milliseconds(150))
        let frames = try await Self.run(engine: engine, options: MessagesWatchOptions(debounceMilliseconds: 5)) {
            engine.sendLiveEvent(.conversationUpdated(
                conversationId: Self.chatA, unread: true, muted: nil, pinned: nil, title: nil
            ))
            // Past the window, the flush is now suspended inside the slow participants lookup.
            Thread.sleep(forTimeInterval: 0.04)
            engine.sendLiveEvent(.conversationUpdated(
                conversationId: Self.chatA, unread: nil, muted: nil, pinned: true, title: nil
            ))
            engine.sendLiveEvent(.conversationDeleted(conversationId: Self.chatA))
        }
        let types = frames.compactMap { $0["type"] as? String }
        let deletedAt = try #require(types.firstIndex(of: "conversation.deleted"))
        #expect(!types[(deletedAt + 1)...].contains("conversation.updated"))
        let updates = Self.frames(frames, ofType: "conversation.updated")
        #expect(updates.count == 1)
        #expect(updates.first?["unread"] as? Bool == true && updates.first?["pinned"] as? Bool == true)
    }

    @Test("Engine warnings and a dying watcher reach the stream; a dead watcher exits 5")
    func warningsAndFatal() async throws {
        let engine = Self.engine()
        let service = MessagesWatchService(
            watchEngine: engine, readEngine: FixtureMessagesReadEngine(conversations: Self.conversations),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let lines = LineBox()
        let exitCode = try await service.run(MessagesWatchOptions(eventTypes: [.messageUpserted]), emit: {
            lines.append($0)
        }, waitUntilCancelled: {
            engine.sendWarning(code: "invented_warning", message: "Invented")
            engine.sendFatalError("Invented failure")
            let forever = AsyncStream<Void> { _ in }
            for await _ in forever {}
        })
        #expect(exitCode == .runtimeOrUncertainFailure)
        #expect(lines.all.contains { $0.contains("invented_warning") })
        #expect(lines.all.last?.contains("watcher_died") == true)
        #expect(engine.stopCount == 1)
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

private final class WarningBox: @unchecked Sendable {
    private let lock = NSLock()
    private var codes: [String] = []

    var all: [String] { lock.withLock { codes } }

    func append(_ code: String, _ message: String) {
        _ = message
        lock.withLock { codes.append(code) }
    }
}
