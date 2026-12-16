@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Synchronization
import Testing

@Suite("CLI Output Contract Messages & Watch Acceptance (S-06, S-07, S-10, S-11, S-14, S-15)")
struct CLIContractMessagesAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T14:00:00Z") ?? Date()

    @Test("S-10 & S-15: messages owe 26-person untitled group previews members, groups reactions, hits >=65% budget")
    func messagesOweGroupSummaryFullAndByteBudget() async throws {
        let attachmentURL = URL(fileURLWithPath: "/tmp").appendingPathComponent("\(UUID().uuidString.prefix(8)).pdf")
        defer { try? FileManager.default.removeItem(at: attachmentURL) }
        try Data("fixture".utf8).write(to: attachmentURL)
        let fixture = Self.makeUntitled26GroupFixture(attachmentURL: attachmentURL)
        let service = MessagesReadService(
            engine: fixture.engine,
            contactResolver: ContactResolver(store: fixture.contactStore),
            now: { Self.fixedNow }
        )

        let summaryPage = try await service.list(MessagesListOptions(owe: true))
        let summaryResult = try summaryPage.renderOutcomePage()
        #expect(summaryResult.exitCode == 0 && summaryResult.stderr.isEmpty)
        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryResult.stdout) as? [String: Any]
        )
        #expect(summaryRoot["meta"] == nil && summaryRoot["partial"] == nil)
        let summaryItem = try #require((summaryRoot["results"] as? [[String: Any]])?.first)
        #expect(summaryItem["participantCount"] as? Int == 26)
        #expect(summaryItem["title"] == nil)
        #expect(summaryItem["label"] == nil)
        let memberPreview = try #require(summaryItem["memberPreview"] as? String)
        #expect(memberPreview.hasPrefix("Jordan Kim, Sam Patel, Alex A01, ") && memberPreview.hasSuffix(", +17"))
        #expect(memberPreview.components(separatedBy: ", ").count == 9)
        #expect(summaryItem["latestMessageId"] as? String == "msg-group-2")
        #expect(summaryItem["participants"] == nil)

        let firstTurn = try #require((summaryItem["turns"] as? [[String: Any]])?.first)
        #expect(firstTurn["at"] == nil && firstTurn["sender"] == nil)
        let turnFrom = try #require(firstTurn["from"] as? [String: Any])
        #expect(turnFrom["handle"] as? String == "+14155550101" && turnFrom["name"] as? String == "Jordan Kim")

        let firstMsg = try #require((firstTurn["messages"] as? [[String: Any]])?.first)
        let grouped = try #require((firstMsg["reactions"] as? [[String: Any]])?.first)
        #expect(grouped["emoji"] as? String == "😂" && grouped["count"] == nil
              && (grouped["senders"] as? [String])?.count == 3)
        #expect((grouped["senders"] as? [String])?.count == 3)

        let attachment = try #require((firstMsg["attachments"] as? [[String: Any]])?.first)
        #expect(attachment["path"] as? String == attachmentURL.path)
        #expect(attachment["mime"] == nil && attachment["fileSize"] as? Int == 42_000)
        #expect(attachment["fileName"] as? String == "agenda.pdf")

        // Pre-cutover legacy envelope UTF-8 bytes on this 26-member untitled group fixture: 2,520 bytes.
        #expect(summaryResult.stdout.count * 100 <= 2_520 * 35)

        let groupID = try #require(summaryItem["id"] as? String)
        let fullPage = try await service.get(MessagesGetOptions(target: groupID))
        let fullResult = try fullPage.renderOutcomePage()
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullResult.stdout) as? [String: Any])
        let fullItem = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect((fullItem["participants"] as? [[String: Any]])?.count == 26)
        let fullTurns = fullItem["turns"] as? [[String: Any]]
        let fullMsgs = fullTurns?.first?["messages"] as? [[String: Any]]
        let fullAttach = (fullMsgs?.first?["attachments"] as? [[String: Any]])?.first
        #expect(fullAttach?["path"] as? String == attachmentURL.path)
    }

    @Test("S-06 & S-07: Degraded Contacts read exits 0 with warnings; batch partial write failure exits 5")
    func degradedContactsExitsZeroAndBatchPartialWriteExitsFive() async throws {
        let fixture = Self.makeUntitled26GroupFixture()
        let degradedService = MessagesReadService(
            engine: fixture.engine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { Self.fixedNow }
        )
        let degradedPage = try await degradedService.list(MessagesListOptions(owe: true))
        let rendered = try degradedPage.renderOutcomePage()
        #expect(rendered.exitCode == 0)
        let root = try #require(try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
        #expect(root["contactsAccess"] as? String == "denied")
        #expect((root["warnings"] as? [String])?.isEmpty == false)
        #expect(root["partial"] == nil)

        let chatID = "iMessage;-;+14155550931"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1, participants: [EngineParticipantSnapshot(handle: "+14155550931")]
            )
        ])
        let advService = MessagesWriteService(
            writeEngine: FixtureMessagesWriteEngine(),
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )
        let batchPage = try await advService.update(
            MessagesUpdateOptions(targets: [chatID, "iMessage;-;+14155559999"], field: .read(true))
        )
        let batchRendered = try batchPage.renderOutcomePage()
        #expect(batchRendered.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let batchObj = try JSONSerialization.jsonObject(with: batchRendered.stdout)
        let batchRoot = try #require(batchObj as? [String: Any])
        #expect(batchRoot["results"] != nil && batchRoot["error"] == nil && batchRoot["partial"] == nil)
    }

    @Test("S-11 & S-14: messages watch emits MessageParticipant on message/reaction frames without participants array")
    func watchFramesUseParticipantAndGroupedReactions() async throws {
        let chatID = "iMessage;-;+14155550901"
        let conv = EngineConversationSnapshot(
            id: chatID, rowId: 1, timestamp: Self.fixedNow,
            participants: [EngineParticipantSnapshot(handle: "+14155550901")]
        )
        let store = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c-1", displayName: "Alex Jordan", phoneHandles: ["+14155550901"])
        ])
        let watchEngine = FixtureMessagesWatchEngine(conversations: [conv])
        let service = MessagesWatchService(
            watchEngine: watchEngine,
            readEngine: FixtureMessagesReadEngine(conversations: [conv]),
            contactResolver: ContactResolver(store: store),
            now: { Self.fixedNow }
        )
        let collected = Mutex<[String]>([])
        _ = try await service.run(
            MessagesWatchOptions(debounceMilliseconds: 5),
            emit: { line in collected.withLock { $0.append(line) } },
            waitUntilCancelled: {
                watchEngine.sendLiveEvent(.messageUpserted(
                    conversationId: chatID,
                    message: EngineMessageSnapshot(
                        id: "m-watch-1", rowId: 11, threadId: chatID, timestamp: Self.fixedNow,
                        senderHandle: "+14155550901", isFromMe: false, text: "Live ping",
                        reactions: [
                            EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550901", isEmoji: true)
                        ]
                    )
                ))
                watchEngine.sendLiveEvent(.reactionUpserted(
                    conversationId: chatID, messageId: "m-watch-1",
                    reaction: EngineReactionSnapshot(reactionKey: "👍", participantHandle: "+14155550901", isEmoji: true)
                ))
                watchEngine.sendLiveEvent(.conversationUpdated(
                    conversationId: chatID, unread: true, muted: false, pinned: false, title: nil
                ))
                try? await Task.sleep(for: .milliseconds(40))
            }
        )
        let snapshotLines = collected.withLock { $0 }
        try Self.assertWatchFrames(snapshotLines)
    }

    @Test("Messages list --owe, list --with, and watch normalize empty chat titles ('') to nil")
    func messagesEmptyStringTitleNormalizedToNil() async throws {
        let engine = Self.makeEmptyTitleMessagesEngine()
        let resolver = ContactResolver(store: FixtureContactStore(status: .granted))
        let service = MessagesReadService(engine: engine, contactResolver: resolver)

        let oweRendered = try SmithRenderer.renderList(await service.list(MessagesListOptions(owe: true)))
        let oweRoot = try #require(try JSONSerialization.jsonObject(with: oweRendered.stdout) as? [String: Any])
        let oweItems = try #require(oweRoot["results"] as? [[String: Any]])
        let groupItem = try #require(oweItems.first { $0["type"] as? String == "group" })
        let singleItem = try #require(oweItems.first { $0["type"] as? String == "single" })
        #expect(groupItem["title"] == nil && (groupItem["memberPreview"] as? String)?.isEmpty == false)
        #expect(singleItem["title"] == nil)

        let whoRendered = try SmithRenderer.renderList(await service.list(MessagesListOptions(with: "+14155550191")))
        let whoRoot = try #require(try JSONSerialization.jsonObject(with: whoRendered.stdout) as? [String: Any])
        let whoItems = try #require(whoRoot["results"] as? [[String: Any]])
        #expect(whoItems.allSatisfy { $0["title"] == nil })

        let watchEvent = LiveBeeperMessagesWatchEngine.conversationUpdate(
            id: "iMessage;+;chat8888", patch: ["title": "", "isPinned": true]
        )
        if case let .conversationUpdated(_, _, _, pinned, title) = watchEvent {
            #expect(pinned == true && title == nil)
        } else {
            Issue.record("Expected .conversationUpdated watch event")
        }
    }

    private static func makeEmptyTitleMessagesEngine() -> FixtureMessagesReadEngine {
        let groupChat = EngineConversationSnapshot(
            id: "iMessage;+;chat8888", rowId: 1, type: "group", title: "",
            timestamp: Date(timeIntervalSince1970: 1_796_457_600), isUnread: true, unreadCount: 1,
            participants: [
                EngineParticipantSnapshot(handle: "+14155550190", isSelf: true),
                EngineParticipantSnapshot(handle: "+14155550191", isSelf: false),
                EngineParticipantSnapshot(handle: "+14155550192", isSelf: false)
            ]
        )
        let singleChat = EngineConversationSnapshot(
            id: "iMessage;-;+14155550191", rowId: 2, type: "single", title: "",
            timestamp: Date(timeIntervalSince1970: 1_796_457_500), isUnread: true, unreadCount: 1,
            participants: [
                EngineParticipantSnapshot(handle: "+14155550190", isSelf: true),
                EngineParticipantSnapshot(handle: "+14155550191", isSelf: false)
            ]
        )
        return FixtureMessagesReadEngine(
            conversations: [groupChat, singleChat],
            messagesByConversation: [
                groupChat.id: [EngineMessageSnapshot(
                    id: "msg-g", rowId: 10, threadId: groupChat.id,
                    timestamp: Date(timeIntervalSince1970: 1_796_457_600),
                    senderHandle: "+14155550191", isFromMe: false, text: "Ping"
                )],
                singleChat.id: [EngineMessageSnapshot(
                    id: "msg-s", rowId: 11, threadId: singleChat.id,
                    timestamp: Date(timeIntervalSince1970: 1_796_457_600),
                    senderHandle: "+14155550191", isFromMe: false, text: "Ping"
                )]
            ]
        )
    }

    private static func assertWatchFrames(_ snapshotLines: [String]) throws {
        let decoded = try snapshotLines.compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let msgFrame = try #require(decoded.first { $0["type"] as? String == "message.upserted" })
        #expect(msgFrame["participants"] == nil)
        let msgObj = try #require(msgFrame["message"] as? [String: Any])
        #expect((msgObj["from"] as? [String: Any])?["name"] as? String == "Alex Jordan")
        #expect(((msgObj["reactions"] as? [[String: Any]])?.first)?["count"] == nil)

        let reactFrame = try #require(decoded.first { $0["type"] as? String == "reaction.upserted" })
        #expect(reactFrame["participants"] == nil)
        let reactObj = try #require(reactFrame["reaction"] as? [String: Any])
        #expect((reactObj["sender"] as? [String: Any])?["name"] as? String == "Alex Jordan")

        let convFrame = try #require(decoded.first { $0["type"] as? String == "conversation.updated" })
        #expect(convFrame["participants"] != nil)
    }
}

private extension CLIContractMessagesAcceptanceTests {
    static func makeUntitled26GroupFixture(attachmentURL: URL? = nil) -> (
        engine: FixtureMessagesReadEngine, contactStore: FixtureContactStore
    ) {
        let chatID = "iMessage;+;chat260001"
        var participants: [EngineParticipantSnapshot] = [
            EngineParticipantSnapshot(handle: "+14155550000", isSelf: true),
            EngineParticipantSnapshot(handle: "+14155550101"),
            EngineParticipantSnapshot(handle: "+14155550102")
        ]
        var cards: [ContactCard] = [
            ContactCard(id: "c-jordan", displayName: "Jordan Kim", phoneHandles: ["+14155550101"]),
            ContactCard(id: "c-sam", displayName: "Sam Patel", phoneHandles: ["+14155550102"])
        ]
        for idx in 1...23 {
            let suffix = String(format: "%02d", idx)
            let handle = "+141555502\(suffix)"
            participants.append(EngineParticipantSnapshot(handle: handle))
            cards.append(ContactCard(id: "c-silent-\(suffix)", displayName: "Alex A\(suffix)", phoneHandles: [handle]))
        }
        let conv = EngineConversationSnapshot(
            id: chatID, rowId: 1, type: "group", title: nil,
            timestamp: fixedNow.addingTimeInterval(-60), isUnread: true, unreadCount: 2, participants: participants
        )
        let messages = [
            EngineMessageSnapshot(
                id: "msg-group-1", rowId: 1, threadId: chatID, timestamp: fixedNow.addingTimeInterval(-120),
                senderHandle: "+14155550101", isFromMe: false, text: "Draft deck attached",
                attachments: [
                    EngineAttachmentSnapshot(
                        id: "att-1", type: "file", srcURL: attachmentURL?.absoluteString,
                        mimeType: "application/pdf", fileName: "agenda.pdf", fileSize: 42_000
                    )
                ],
                reactions: [
                    EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550102", isEmoji: true),
                    EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550201", isEmoji: true),
                    EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550202", isEmoji: true)
                ]
            ),
            EngineMessageSnapshot(
                id: "msg-group-2", rowId: 2, threadId: chatID, timestamp: fixedNow.addingTimeInterval(-60),
                senderHandle: "+14155550102", isFromMe: false, text: "Can you confirm?"
            )
        ]
        let engine = FixtureMessagesReadEngine(
            conversations: [conv], messagesByConversation: [chatID: messages]
        )
        return (engine, FixtureContactStore(status: .granted, cards: cards))
    }
}
