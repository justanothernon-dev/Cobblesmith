import Foundation
import SmithCore
import SmithIdentity
import CobbleMessages
import SmithTestSupport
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
            readEngine: FixtureMessagesReadEngine(conversations: [conv]),
            contactResolver: ContactResolver(store: contactStore),
            now: { now }
        )

        let collector = WatchLineCollector()
        let exitCode = try await service.run(
            MessagesWatchOptions(debounceMilliseconds: 5),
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
        #expect((reactionFrame?["reaction"] as? [String: Any])?["emoji"] as? String == "heart")
        #expect(frames.first?["type"] as? String == "ready")
        let hasWarning = frames.contains {
            ($0["type"] as? String) == "warning" && ($0["code"] as? String) == "invented_warning"
        }
        #expect(hasWarning)
    }

    @Test("watch --chat narrows to its Conversation before subscribing and renders Messages like thread --view full")
    func watchChatFilterAndFullRendering() async throws {
        let now = Self.fixedNow
        let chatA = "iMessage;-;+14155550901"
        let (service, watchEngine) = WatchTestHelpers.makeRichFixtureService(now: now, chatA: chatA)

        let collector = WatchLineCollector()
        _ = try await service.run(
            MessagesWatchOptions(chatTargets: [chatA], debounceMilliseconds: 5),
            emit: { collector.append($0) },
            waitUntilCancelled: {
                WatchTestHelpers.emitRichMessages(to: watchEngine, chatA: chatA, now: now)
                try? await Task.sleep(for: .milliseconds(30))
            }
        )

        let frames = try collector.decodedObjects()
        #expect(frames.first?["type"] as? String == "ready")
        #expect(frames.first?["contactsAccess"] as? String == "denied")
        #expect(frames.contains { ($0["code"] as? String) == "contacts_degraded" })
        let upserts = frames.filter { ($0["type"] as? String) == "message.upserted" }
        #expect(upserts.compactMap { $0["conversationId"] as? String } == [chatA])
        let message = try #require(upserts.first?["message"] as? [String: Any])
        #expect((message["from"] as? [String: Any])?["handle"] as? String == "+14155550901")
        let links = try #require(message["links"] as? [[String: Any]])
        #expect(links.first?["url"] as? String == "https://example.invalid/story")
        let buttons = try #require(message["buttons"] as? [[String: Any]])
        #expect(buttons.first?["label"] as? String == "Open")
        let reactions = try #require(message["reactions"] as? [[String: Any]])
        #expect(reactions.compactMap { $0["emoji"] as? String } == ["laugh", "🖼️"])
        #expect(upserts.allSatisfy { $0["replayed"] == nil })
    }

    @Test("cobble messages watch CLI exposes flags and streaming help without legacy flags")
    func cliExposesWatchFlags() async throws {
        let binaryURL = try TestCLI.executable()
        let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "watch", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("--chat"))
        #expect(!help.stdout.contains("--after-rowid"))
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
                throw SmithError(code: "invalid_ndjson", message: "Expected single-line JSON object.")
            }
            return obj
        }
    }
}

private enum WatchTestHelpers {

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
        watchEngine.sendWarning(code: "invented_warning", message: "Invented upstream warning")
        watchEngine.sendLiveEvent(.conversationDeleted(conversationId: chatID))
    }

    static func makeRichFixtureService(
        now: Date, chatA: String
    ) -> (MessagesWatchService, FixtureMessagesWatchEngine) {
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
        let watchEngine = FixtureMessagesWatchEngine(conversations: convs)
        let service = MessagesWatchService(
            watchEngine: watchEngine,
            readEngine: FixtureMessagesReadEngine(conversations: convs),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        )
        return (service, watchEngine)
    }

    static func emitRichMessages(to watchEngine: FixtureMessagesWatchEngine, chatA: String, now: Date) {
        let rich = EngineMessageSnapshot(
            id: "guid-101", rowId: 101, threadId: chatA, timestamp: now,
            senderHandle: "+14155550901", isFromMe: false, text: "Invented rich card",
            reactions: [
                EngineReactionSnapshot(reactionKey: "laugh", participantHandle: "+14155550901"),
                EngineReactionSnapshot(reactionKey: "sticker", participantHandle: "+14155550901")
            ],
            links: [MessageLinkItem(url: "https://example.invalid/story", title: "Invented story")],
            buttons: [MessageButtonItem(label: "Open", url: "https://example.invalid/open")]
        )
        let other = EngineMessageSnapshot(
            id: "guid-103", rowId: 103, threadId: "iMessage;-;+14155550902", timestamp: now,
            senderHandle: "+14155550902", isFromMe: false, text: "Other chat filtered out"
        )
        watchEngine.sendLiveEvent(.messageUpserted(conversationId: chatA, message: rich))
        watchEngine.sendLiveEvent(.messageUpserted(conversationId: "iMessage;-;+14155550902", message: other))
    }
}
