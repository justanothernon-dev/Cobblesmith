import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Testing

@Suite("Messages Unread, Recent, and Owe Behavior Acceptance")
struct MessagesCoreReadsAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    @Test("unread defaults to 15, includes older Conversations and preserves marked-unread Turns")
    func unreadPagingMarkedUnreadAndTurnGrouping() async throws {
        let now = Self.fixedNow
        let contactStore = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Alex Rivera", phoneHandles: ["+14155550101"])
        ])
        let service = MessagesReadService(
            engine: MessagesReadsTestFixtures.makeUnreadFixture(now: now),
            contactResolver: ContactResolver(store: contactStore),
            now: { now }
        )

        let defaultOut = try await service.list(MessagesListOptions(unread: true))
        #expect(defaultOut.resolvedExitCode == .success)
        #expect(defaultOut.results.count == 15)
        #expect(defaultOut.results[0].participants == nil)
        let alex = defaultOut.results[0].turns.map(\.from).first(where: { $0.handle == "+14155550101" })
        #expect(alex?.name == "Alex Rivera")
        #expect(defaultOut.results[0].turns.count == 3)
        #expect(defaultOut.results[0].turns[1].messages.count == 2)
        #expect(defaultOut.results[1].markedUnread == true)

        let noGroupsOut = try await service.list(MessagesListOptions(unread: true, noGroups: true))
        #expect(!noGroupsOut.results.contains(where: { $0.type == "group" }))

        let cursor = try #require(defaultOut.outcome.nextCursor)
        let allOut = try await service.list(MessagesListOptions(unread: true, cursor: cursor))
        #expect(allOut.results.count == 5)
        let oldChat = allOut.results.first(where: { $0.id == "iMessage;-;+14155550201" })
        #expect(oldChat?.turns.isEmpty == false)
    }

    @Test("recent honors time windows and owe ignores Reaction actions when determining the last speaker")
    func recentTimeWindowsAndOweSpeakerRules() async throws {
        let now = Self.fixedNow
        let humanChat = "iMessage;-;+14155550301"
        let service = MessagesReadService(
            engine: MessagesReadsTestFixtures.makeRecentAndOweFixture(now: now),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )

        let recentWindow = try await service.list(MessagesListOptions(since: "20m"))
        #expect(recentWindow.results.count == 4)
        let owed = try await service.list(MessagesListOptions(owe: true))
        // The short code and the Apple Business Handle are automated 1:1 senders; the rest stay owed.
        #expect(owed.results.count == 3)
        #expect(owed.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])
        let human = try #require(owed.results.first { $0.id == humanChat })
        #expect(human.latestMessageId == human.turns.last?.messages.last?.id)
        #expect(human.latestMessageId != nil)
    }

    @Test("Reactions preserve classic keys and custom emoji and attachments resolve local path or loading: true")
    func unicodeReactionsAndAttachmentsContract() async throws {
        let now = Self.fixedNow
        let png = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: png) }
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)
        let service = MessagesReadService(
            engine: MessagesReadsTestFixtures.makeRichMediaFixture(now: now, png: png),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
        let output = try await service.list(MessagesListOptions())
        let rendered = try #require(output.results.first?.turns.first?.messages.first)

        #expect(rendered.reactions?.map(\.emoji) == ["heart", "like", "dislike", "laugh", "emphasize", "question", "🔥"])
        #expect(rendered.attachments?.count == 2)
        #expect(rendered.attachments?[0].path == png.path)
        #expect(rendered.attachments?[0].loading == nil)
        #expect(rendered.attachments?[1].path == nil)
        #expect(rendered.attachments?[1].loading == true)
    }

    @Test("Opaque (timestamp, rowId) cursor paginates equal-timestamp bursts with zero skips or duplicates")
    func opaqueCursorHandlesEqualTimestampTies() async throws {
        let sameTime = Self.fixedNow
        let service = MessagesReadService(
            engine: MessagesReadsTestFixtures.makeEqualTimestampFixture(timestamp: sameTime),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { sameTime }
        )

        var seen: [String] = []
        var cursor: String?
        for _ in 0..<5 {
            let page = try await service.list(MessagesListOptions(limit: 2, cursor: cursor))
            seen.append(contentsOf: page.results.map(\.id))
            cursor = page.outcome.nextCursor
            if cursor == nil { break }
        }

        #expect(seen.count == 5)
        #expect(Set(seen).count == 5)
    }

    @Test("Partial batch reads keep readable items with line-1 warnings and exit 0; denied Contacts degrades")
    func partialFailureAndDegradedContactsHandling() async throws {
        let now = Self.fixedNow
        let goodChat = "iMessage;-;+14155550601"
        let brokenChat = "iMessage;-;+14155550602"
        let partialOut = try await MessagesReadService(
            engine: MessagesReadsTestFixtures.makePartialFailureFixture(now: now, includeBroken: true),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { now }
        ).list(MessagesListOptions())

        #expect(partialOut.resolvedExitCode == .success)
        #expect(partialOut.outcome.warnings?.isEmpty == false)
        #expect(partialOut.extras.contactsAccess == "denied")
        #expect(partialOut.results.count == 2)
        #expect(partialOut.results.first(where: { $0.id == goodChat })?.turns.count == 1)
        #expect(partialOut.results.first(where: { $0.id == brokenChat })?.error?.code == "decode_failed")

        let cleanDenied = try await MessagesReadService(
            engine: MessagesReadsTestFixtures.makePartialFailureFixture(now: now, includeBroken: false),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .notDetermined)),
            now: { now }
        ).list(MessagesListOptions())
        #expect(cleanDenied.resolvedExitCode == .success)
        #expect(cleanDenied.outcome.warnings?.isEmpty == false)
        #expect(cleanDenied.extras.contactsAccess == "not_determined")
    }
}

private enum MessagesReadsTestFixtures {
    struct ChatSeed {
        let id: String
        let handle: String
        let rowId: Int64
        let delta: TimeInterval
        let isSelfMsg: Bool
        let text: String
        let hasReaction: Bool
    }

    static func makeUnreadFixture(now: Date) -> FixtureMessagesReadEngine {
        var conversations: [EngineConversationSnapshot] = []
        var messagesByChat: [String: [EngineMessageSnapshot]] = [:]

        for index in 1...18 {
            let handle = "+1415555\(String(format: "%04d", 100 + index))"
            let chatID = "iMessage;-;\(handle)"
            let stamp = now.addingTimeInterval(TimeInterval(-index * 3600))
            conversations.append(EngineConversationSnapshot(
                id: chatID,
                rowId: Int64(1000 - index),
                type: index == 3 ? "group" : "single",
                title: index == 3 ? "Project Team" : nil,
                timestamp: stamp,
                isUnread: true,
                unreadCount: 1,
                isMarkedUnread: index == 2,
                participants: [
                    EngineParticipantSnapshot(handle: handle),
                    EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
                ]
            ))
            messagesByChat[chatID] = sampleTurnsMessages(chatID: chatID, peer: handle, stamp: stamp, index: index)
        }

        for offset in 1...2 {
            let handle = "+1415555\(String(format: "%04d", 200 + offset))"
            let chatID = "iMessage;-;\(handle)"
            let stamp = now.addingTimeInterval(TimeInterval(-(6 + offset) * 86_400))
            conversations.append(EngineConversationSnapshot(
                id: chatID,
                rowId: Int64(500 - offset),
                timestamp: stamp,
                isUnread: true,
                unreadCount: 1,
                participants: [EngineParticipantSnapshot(handle: handle)]
            ))
            messagesByChat[chatID] = [
                EngineMessageSnapshot(
                    id: "old-\(offset)",
                    rowId: Int64(500 - offset),
                    threadId: chatID,
                    timestamp: stamp,
                    senderHandle: handle,
                    isFromMe: false,
                    text: "Old message outside 5d context"
                )
            ]
        }

        return FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: messagesByChat)
    }

    static func sampleTurnsMessages(
        chatID: String,
        peer: String,
        stamp: Date,
        index: Int
    ) -> [EngineMessageSnapshot] {
        let baseRow = Int64(2000 + index * 10)
        return [
            EngineMessageSnapshot(
                id: "m-\(index)-1", rowId: baseRow, threadId: chatID,
                timestamp: stamp.addingTimeInterval(-600), senderHandle: "+14155550199",
                isFromMe: true, text: "Older self turn"
            ),
            EngineMessageSnapshot(
                id: "m-\(index)-2", rowId: baseRow + 1, threadId: chatID,
                timestamp: stamp.addingTimeInterval(-120), senderHandle: peer,
                isFromMe: false, text: "Turn A msg 1"
            ),
            EngineMessageSnapshot(
                id: "m-\(index)-3", rowId: baseRow + 2, threadId: chatID,
                timestamp: stamp.addingTimeInterval(-60), senderHandle: peer,
                isFromMe: false, text: "Turn A msg 2"
            ),
            EngineMessageSnapshot(
                id: "m-\(index)-4", rowId: baseRow + 3, threadId: chatID,
                timestamp: stamp, senderHandle: "+14155550199",
                isFromMe: true, text: "Latest turn"
            )
        ]
    }

    static func makeRecentAndOweFixture(now: Date) -> FixtureMessagesReadEngine {
        let seeds: [ChatSeed] = [
            ChatSeed(id: "iMessage;-;+14155550301", handle: "+14155550301", rowId: 10, delta: -3600,
                     isSelfMsg: false, text: "Can you confirm?", hasReaction: false),
            ChatSeed(id: "iMessage;-;+14155550302", handle: "+14155550302", rowId: 11, delta: -1800,
                     isSelfMsg: true, text: "Sent it over", hasReaction: true),
            ChatSeed(id: "SMS;-;54321", handle: "54321", rowId: 12, delta: -900,
                     isSelfMsg: false, text: "Code: 123456", hasReaction: false),
            ChatSeed(id: "SMS;-;+18005550199", handle: "+18005550199", rowId: 13, delta: -600,
                     isSelfMsg: false, text: "Delivery update", hasReaction: false),
            ChatSeed(id: "RCS;-;alerts@rbm.goog", handle: "alerts@rbm.goog", rowId: 14, delta: -300,
                     isSelfMsg: false, text: "RCS alert", hasReaction: false),
            ChatSeed(id: "iMessage;-;urn:biz:example-store", handle: "urn:biz:example-store", rowId: 15, delta: -120,
                     isSelfMsg: false, text: "Business reply", hasReaction: false)
        ]
        var conversations: [EngineConversationSnapshot] = []
        var messagesByChat: [String: [EngineMessageSnapshot]] = [:]
        for seed in seeds {
            let stamp = now.addingTimeInterval(seed.delta)
            conversations.append(EngineConversationSnapshot(
                id: seed.id, rowId: seed.rowId, timestamp: stamp,
                participants: [
                    EngineParticipantSnapshot(handle: seed.handle),
                    EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
                ]
            ))
            let reacts = seed.hasReaction
                ? [EngineReactionSnapshot(reactionKey: "heart", participantHandle: seed.handle)]
                : []
            messagesByChat[seed.id] = [
                EngineMessageSnapshot(
                    id: "msg-\(seed.rowId)", rowId: 100 + seed.rowId, threadId: seed.id,
                    timestamp: stamp, senderHandle: seed.isSelfMsg ? "+14155550199" : seed.handle,
                    isFromMe: seed.isSelfMsg, text: seed.text, reactions: reacts
                )
            ]
        }
        return FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: messagesByChat)
    }

    static func makeRichMediaFixture(now: Date, png: URL) -> FixtureMessagesReadEngine {
        let chatID = "iMessage;-;+14155550401"
        let msg = EngineMessageSnapshot(
            id: "msg-rich", rowId: 500, threadId: chatID, timestamp: now,
            senderHandle: "+14155550401", isFromMe: false, text: "Check these",
            attachments: [
                EngineAttachmentSnapshot(id: "att-png", type: "img", srcURL: png.absoluteString,
                                         mimeType: "image/png"),
                EngineAttachmentSnapshot(id: "att-icloud", type: "img", srcURL: "asset://imessage/cloud",
                                         mimeType: "image/heic", isLoading: true)
            ],
            reactions: [
                EngineReactionSnapshot(reactionKey: "heart", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "like", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "dislike", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "laugh", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "emphasize", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "question", participantHandle: "+14155550199"),
                EngineReactionSnapshot(reactionKey: "🔥", participantHandle: "+14155550199", isEmoji: true)
            ]
        )
        let conv = EngineConversationSnapshot(
            id: chatID, rowId: 50, timestamp: now,
            participants: [
                EngineParticipantSnapshot(handle: "+14155550401"),
                EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
            ]
        )
        return FixtureMessagesReadEngine(
            conversations: [conv],
            messagesByConversation: [chatID: [msg]]
        )
    }

    static func makeEqualTimestampFixture(timestamp: Date) -> FixtureMessagesReadEngine {
        let conversations = (1...5).map { idx in
            EngineConversationSnapshot(
                id: "iMessage;-;+141555505\(String(format: "%02d", idx))",
                rowId: Int64(100 + idx), timestamp: timestamp,
                participants: [EngineParticipantSnapshot(handle: "+141555505\(String(format: "%02d", idx))")]
            )
        }
        var messagesByChat: [String: [EngineMessageSnapshot]] = [:]
        for conv in conversations {
            messagesByChat[conv.id] = [
                EngineMessageSnapshot(
                    id: "msg-\(conv.rowId)", rowId: conv.rowId, threadId: conv.id,
                    timestamp: timestamp, senderHandle: conv.participants[0].handle,
                    isFromMe: false, text: "Tie burst \(conv.rowId)"
                )
            ]
        }
        return FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: messagesByChat)
    }

    static func makePartialFailureFixture(now: Date, includeBroken: Bool) -> FixtureMessagesReadEngine {
        let goodChat = "iMessage;-;+14155550601"
        let brokenChat = "iMessage;-;+14155550602"
        let goodConv = EngineConversationSnapshot(
            id: goodChat, rowId: 1, timestamp: now,
            participants: [EngineParticipantSnapshot(handle: "+14155550601")]
        )
        let brokenConv = EngineConversationSnapshot(
            id: brokenChat, rowId: 2, timestamp: now.addingTimeInterval(-60),
            participants: [EngineParticipantSnapshot(handle: "+14155550602")]
        )
        let goodMessages = [
            EngineMessageSnapshot(
                id: "good-1", rowId: 10, threadId: goodChat, timestamp: now,
                senderHandle: "+14155550601", isFromMe: false, text: "Readable message"
            )
        ]
        return FixtureMessagesReadEngine(
            conversations: includeBroken ? [goodConv, brokenConv] : [goodConv],
            messagesByConversation: [goodChat: goodMessages],
            conversationErrors: includeBroken
                ? [brokenChat: ConversationInlineError(code: "decode_failed", message: "Corrupted")]
                : [:]
        )
    }
}

extension MessagesCoreReadsAcceptanceTests {
    @Test("A one-Turn thread page preserves latestMessageId and resumes at the omitted Turn")
    func latestMessageIdAndContinuationForOneTurnPage() async throws {
        let chat = "iMessage;-;peer@example.invalid"
        let now = Self.fixedNow
        let earlier = EngineMessageSnapshot(
            id: "question", rowId: 1, threadId: chat, timestamp: now,
            senderHandle: "peer@example.invalid", isFromMe: false, text: "Question"
        )
        let latest = EngineMessageSnapshot(
            id: "answer", rowId: 2, threadId: chat, timestamp: now,
            senderHandle: "self@example.invalid", isFromMe: true, text: "Answer"
        )
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [.init(id: chat, rowId: 1, timestamp: now)],
                messagesByConversation: [chat: [latest, earlier]]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let thread = try await service.get(.init(target: chat, limit: 1))
        let item = try #require(thread.results.first)
        #expect(item.latestMessageId == "answer" && item.turns.count == 1)
        // A whole Turn fits the page, so nothing is truncated and line 1 alone carries the continuation.
        #expect(item.truncated == nil && item.olderCursor == nil)
        let cursor = try #require(thread.outcome.nextCursor)
        let older = try await service.get(.init(target: chat, limit: 1, cursor: cursor))
        #expect(older.results.first?.latestMessageId == "question")
        #expect(older.outcome.nextCursor == nil)
    }
}
