import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

/// `unread`, `owe` and `recent` always name the newest Message, even when the context window is empty.
@Suite("Messages latestMessageId gap fill")
struct MessagesLatestMessageIdTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    @Test("owe with a narrow context window keeps latestMessageId while turns stay empty")
    func oweEmptyWindow() async throws {
        let (engine, chat) = Self.fixture(messages: [Row(id: "in-old", minutesAgo: 180, isAction: false)])
        let output = try await Self.service(engine).owe(MessagesReadOptions(contextSince: "1h"))
        let item = try #require(output.results.first { $0.id == chat })
        #expect(item.windowEmpty == true && item.turns.isEmpty)
        #expect(item.latestMessageId == "in-old")
    }

    @Test("recent with an empty window names the newest displayable Message, skipping actions")
    func recentEmptyWindowSkipsActions() async throws {
        let (engine, chat) = Self.fixture(messages: [
            Row(id: "in-old", minutesAgo: 300, isAction: false), Row(id: "tapback", minutesAgo: 200, isAction: true)
        ])
        let output = try await Self.service(engine).recent(MessagesReadOptions(contextSince: "1h"))
        let item = try #require(output.results.first { $0.id == chat })
        #expect(item.turns.isEmpty)
        #expect(item.latestMessageId == "in-old")
    }

    @Test("When Turns exist the last Turn still decides latestMessageId")
    func turnsStillDecide() async throws {
        let (engine, chat) = Self.fixture(messages: [
            Row(id: "in-1", minutesAgo: 30, isAction: false), Row(id: "in-2", minutesAgo: 10, isAction: false)
        ])
        let output = try await Self.service(engine).recent()
        let item = try #require(output.results.first { $0.id == chat })
        #expect(item.latestMessageId == "in-2")
        #expect(item.turns.last?.messages.last?.id == "in-2")
    }

    private struct Row {
        let id: String
        let minutesAgo: Double
        let isAction: Bool
    }

    private static func fixture(messages: [Row]) -> (FixtureMessagesReadEngine, String) {
        let chat = "iMessage;-;+15550100171"
        let conversation = EngineConversationSnapshot(
            id: chat, rowId: 7, timestamp: fixedNow.addingTimeInterval(-60), isUnread: true, unreadCount: 1,
            participants: [.init(handle: "+15550100171"), .init(handle: "+15550100199", isSelf: true)]
        )
        let snapshots = messages.map { item in
            EngineMessageSnapshot(
                id: item.id, rowId: Int64(item.id.count), threadId: chat,
                timestamp: fixedNow.addingTimeInterval(-item.minutesAgo * 60),
                senderHandle: "+15550100171", isFromMe: false,
                text: item.isAction ? nil : "Invented text", isAction: item.isAction
            )
        }
        return (FixtureMessagesReadEngine(conversations: [conversation], messagesByConversation: [chat: snapshots]),
                chat)
    }

    private static func service(_ engine: FixtureMessagesReadEngine) -> MessagesReadService {
        let now = fixedNow
        return MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)), now: { now }
        )
    }
}
