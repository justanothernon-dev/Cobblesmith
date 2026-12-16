@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Messages fixed page budget and owe automated skip")
struct MessagesPilotReadBoundsTests {
    private static let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("A wide --since window without --turns stops backward page loads at the 50-Message budget")
    func wideSinceWindowStopsAtMessageBudget() async throws {
        let chat = "iMessage;-;+14155550401"
        let since = Self.now.addingTimeInterval(-30 * 86_400)
        // Ten backward pages of 20 Messages each, all inside the window.
        let pages: [[EngineMessageSnapshot]] = (0..<10).map { page in
            (0..<20).map { offset in
                let index = page * 20 + offset
                return EngineMessageSnapshot(
                    id: "m-\(index)", rowId: Int64(1_000 - index), threadId: chat,
                    timestamp: Self.now.addingTimeInterval(Double(-index * 60)),
                    senderHandle: "+14155550401", isFromMe: false, text: "note \(index)"
                )
            }
        }
        let request = MessageHistoryRequest(minTimestamp: since)
        #expect(request.minTurnCount == nil && request.maxMessages == 50)

        var loadedPages = 0
        var hydratedGuids: [String] = []
        let messages = try await LiveBeeperMessagesEngine().fetchBoundedMessages(
            conversationId: chat,
            request: request,
            loadPage: { _, _ in
                let page = pages[loadedPages]
                loadedPages += 1
                let oldest = page[page.count - 1].timestamp
                return MessageHistoryPage(
                    messages: page,
                    boundary: MessagesFormatting.cocoaNanoseconds(oldest, rounding: .up),
                    hasMore: loadedPages < pages.count
                )
            },
            loadMessages: { guids in
                hydratedGuids += guids
                return []
            }
        )
        // 3 pages (60 Messages) prove the 50-Message page and its continuation; the other 7 stay unread.
        #expect(loadedPages == 3)
        #expect(messages.count == 60)
        #expect(hydratedGuids.isEmpty)
    }

    @Test("thread --since without --turns pages the whole window in 50-Message pages via nextCursor")
    func sinceWindowPagesByMessageBudget() async throws {
        let chat = "iMessage;-;+14155550402"
        let messages = (0..<70).map { index in
            EngineMessageSnapshot(
                id: "w-\(index)", rowId: Int64(index + 1), threadId: chat,
                timestamp: Self.now.addingTimeInterval(Double(index - 70) * 60),
                senderHandle: index.isMultiple(of: 2) ? "+14155550402" : "+14155550000",
                isFromMe: !index.isMultiple(of: 2), text: "line \(index)"
            )
        }
        let service = Self.service(
            [EngineConversationSnapshot(id: chat, rowId: 1, timestamp: Self.now)], [chat: messages]
        )
        let page1 = try await service.get(MessagesGetOptions(target: chat, since: "1d"))
        #expect(page1.results.first?.turns.flatMap(\.messages).count == 50)
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try await service.get(MessagesGetOptions(target: chat, since: "1d", cursor: cursor))
        #expect(page2.results.first?.turns.flatMap(\.messages).count == 20)
        #expect(page2.outcome.nextCursor == nil)

        let bounded = try await service.get(MessagesGetOptions(target: chat, limit: 2, since: "1d"))
        #expect(bounded.results.first?.turns.count == 2)
        let invalid = await #expect(throws: SmithError.self) {
            try await service.get(MessagesGetOptions(target: chat, limit: 0))
        }
        #expect(invalid?.exitCode == .usageError)
    }

    @Test("owe skips automated 1:1 Conversations before loading their history and never skips groups")
    func oweSkipsAutomatedSinglesBeforeLoadingHistory() async throws {
        let human = "iMessage;-;+14155550411"
        let group = "iMessage;+;chat-with-short-code"
        func entry(
            _ id: String, _ handles: [String], type: String = "single", selfLast: Bool? = nil, age: Double
        ) -> EngineConversationSnapshot {
            EngineConversationSnapshot(
                id: id, rowId: Int64(1_000 - age), type: type, timestamp: Self.now.addingTimeInterval(-age),
                participants: handles.map { EngineParticipantSnapshot(handle: $0) }, lastSpeakerIsSelf: selfLast
            )
        }
        let conversations = [
            entry("SMS;-;22395", ["22395"], age: 0),
            entry("SMS;-;UBER", ["UBER"], selfLast: false, age: 60),
            entry("SMS;-;40404", ["40404"], selfLast: true, age: 120),
            entry(group, ["22395", "+14155550412"], type: "group", age: 180),
            entry(human, ["+14155550411"], age: 240)
        ]
        var history: [String: [EngineMessageSnapshot]] = [:]
        for (index, chat) in conversations.enumerated() {
            history[chat.id] = [EngineMessageSnapshot(
                id: "m-\(index)", rowId: Int64(index + 1), threadId: chat.id,
                timestamp: chat.timestamp ?? Self.now, senderHandle: chat.participants[0].handle,
                isFromMe: false, text: "hello"
            )]
        }
        let engine = FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: history)
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { Self.now }
        )

        let owed = try await service.list(MessagesListOptions(owe: true))
        #expect(owed.results.map(\.id) == [group, human])
        // The answered short code is not owed, so it is neither loaded nor counted as skipped.
        #expect(owed.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])
        #expect(engine.listMessagesCalls == [group, human])

        let recent = try await service.list()
        #expect(recent.results.count == 5 && (recent.outcome.warnings ?? []).isEmpty)
    }

    @Test("owe reports one skipped automated Conversation in the singular")
    func oweSingularSkipWarning() async throws {
        let chat = EngineConversationSnapshot(
            id: "SMS;-;urn:biz:example", rowId: 1, timestamp: Self.now,
            participants: [EngineParticipantSnapshot(handle: "urn:biz:example")]
        )
        let engine = FixtureMessagesReadEngine(conversations: [chat])
        let owed = try await Self.service([chat], [:], engine: engine).list(MessagesListOptions(owe: true))
        #expect(owed.results.isEmpty)
        #expect(owed.outcome.warnings == ["Skipped 1 automated 1:1 Conversation."])
        #expect(engine.listMessagesCalls.isEmpty)
    }

    @Test("Automated Sender patterns match business Handles, short codes, and sender IDs only", arguments: [
        ("urn:biz:example", true), ("URN:BIZ:Example", true), ("22395", true), ("729725", true),
        ("227-898", true), ("UBER", true), ("FEDEX", true), ("Chase", true),
        ("+14155550101", false), ("(415) 555-0101", false), ("peer@example.invalid", false),
        ("12", false), ("1234567", false), ("", false)
    ])
    func automatedHandlePatterns(handle: String, expected: Bool) {
        #expect(MessagesAutomatedHandle.isAutomated(handle) == expected)
    }

    private static func service(
        _ conversations: [EngineConversationSnapshot], _ history: [String: [EngineMessageSnapshot]],
        engine: FixtureMessagesReadEngine? = nil
    ) -> MessagesReadService {
        MessagesReadService(
            engine: engine ?? FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: history),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
    }
}
