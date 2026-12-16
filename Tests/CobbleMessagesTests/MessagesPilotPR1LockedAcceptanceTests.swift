@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

private enum PilotPR1Fixtures {
    static func makeMessage(
        id: String,
        rowId: Int64,
        chat: String,
        at timestamp: Date,
        from handle: String,
        isFromMe: Bool = false,
        text: String? = "hello",
        attachments: [EngineAttachmentSnapshot] = [],
        links: [MessageLinkItem] = [],
        buttons: [MessageButtonItem] = []
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id,
            rowId: rowId,
            threadId: chat,
            timestamp: timestamp,
            senderHandle: handle,
            isFromMe: isFromMe,
            text: text,
            attachments: attachments,
            links: links,
            buttons: buttons
        )
    }

    static func makeGroupService(now: Date, groupID: String) -> MessagesReadService {
        let handles = (1...9).map { String(format: "+141555501%02d", $0) }
        let participants = [EngineParticipantSnapshot(handle: "+14155550000", isSelf: true)]
            + handles.map { EngineParticipantSnapshot(handle: $0) }
        let cards = handles.enumerated().map { idx, handle in
            ContactCard(id: "c-\(idx)", displayName: "Person \(idx + 1)", phoneHandles: [handle])
        }
        let attachment = EngineAttachmentSnapshot(
            id: "att-1",
            type: "image",
            srcURL: nil,
            mimeType: "image/png",
            fileName: "menu.png",
            fileSize: 4096,
            isLoading: true
        )
        let msg = makeMessage(
            id: "m-card",
            rowId: 10,
            chat: groupID,
            at: now,
            from: handles[0],
            text: "Check this",
            attachments: [attachment],
            links: [MessageLinkItem(url: "https://example.com", title: "Spot")],
            buttons: [MessageButtonItem(label: "Book", url: "https://example.com/book")]
        )
        let conv = EngineConversationSnapshot(
            id: groupID,
            rowId: 100,
            type: "group",
            title: "Friday Crew",
            timestamp: now,
            isUnread: true,
            unreadCount: 1,
            participants: participants
        )
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [conv], messagesByConversation: [groupID: [msg]]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted, cards: cards)),
            now: { now }
        )
    }

    static func makeTurnsAndBurstService(
        now: Date,
        fiveTurnChat: String,
        burstChat: String
    ) -> MessagesReadService {
        let fiveTurnMessages: [EngineMessageSnapshot] = (0..<5).flatMap { turn in
            let fromMe = turn.isMultiple(of: 2)
            let sender = fromMe ? "+14155550000" : "+14155550201"
            return (0..<2).map { offset in
                let idx = turn * 2 + offset
                return makeMessage(
                    id: "m-\(idx)",
                    rowId: Int64(idx + 1),
                    chat: fiveTurnChat,
                    at: now.addingTimeInterval(Double(idx * 10)),
                    from: sender,
                    isFromMe: fromMe,
                    text: "msg \(idx)"
                )
            }
        }
        let burstMessages = (0..<80).map { idx in
            makeMessage(
                id: "b-\(idx)",
                rowId: Int64(100 + idx),
                chat: burstChat,
                at: now.addingTimeInterval(Double(idx)),
                from: "+14155550202",
                text: "burst \(idx)"
            )
        }
        let convs = [
            EngineConversationSnapshot(
                id: fiveTurnChat,
                rowId: 1,
                timestamp: now.addingTimeInterval(200),
                participants: [EngineParticipantSnapshot(handle: "+14155550201")]
            ),
            EngineConversationSnapshot(
                id: burstChat,
                rowId: 2,
                timestamp: now.addingTimeInterval(150),
                participants: [EngineParticipantSnapshot(handle: "+14155550202")]
            )
        ]
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: convs,
                messagesByConversation: [fiveTurnChat: fiveTurnMessages, burstChat: burstMessages]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now.addingTimeInterval(300) }
        )
    }

    private static func oweEntry(
        id: String,
        rowId: Int64,
        type: String = "single",
        handles: [String],
        at timestamp: Date
    ) -> (EngineConversationSnapshot, [EngineMessageSnapshot]) {
        let conv = EngineConversationSnapshot(
            id: id,
            rowId: rowId,
            type: type,
            timestamp: timestamp,
            participants: handles.map { EngineParticipantSnapshot(handle: $0) }
        )
        let msg = makeMessage(id: "m-\(rowId)", rowId: rowId * 10, chat: id, at: timestamp, from: handles[0])
        return (conv, [msg])
    }

    static func makeOweAutomatedSkipService(now: Date) -> MessagesReadService {
        var entries: [(EngineConversationSnapshot, [EngineMessageSnapshot])] = []
        let preAutomated = ["22395", "729725", "UBER", "FEDEX", "urn:biz:example"]
        for (idx, handle) in preAutomated.enumerated() {
            entries.append(
                oweEntry(
                    id: "SMS;-;\(handle)",
                    rowId: Int64(1000 - idx),
                    handles: [handle],
                    at: now.addingTimeInterval(Double(500 - idx))
                )
            )
        }
        for idx in 0..<14 {
            let handle = String(format: "+141555510%02d", idx)
            entries.append(
                oweEntry(
                    id: "iMessage;-;\(handle)",
                    rowId: Int64(800 - idx),
                    handles: [handle],
                    at: now.addingTimeInterval(Double(400 - idx))
                )
            )
        }
        entries.append(
            oweEntry(
                id: "iMessage;+;group-with-bot",
                rowId: 780,
                type: "group",
                handles: ["22395", "+14155551099"],
                at: now.addingTimeInterval(380)
            )
        )
        entries.append(oweEntry(id: "SMS;-;Chase", rowId: 700, handles: ["Chase"], at: now.addingTimeInterval(300)))
        entries.append(oweEntry(id: "SMS;-;54321", rowId: 699, handles: ["54321"], at: now.addingTimeInterval(299)))
        entries.append(
            oweEntry(
                id: "iMessage;-;+14155551098",
                rowId: 650,
                handles: ["+14155551098"],
                at: now.addingTimeInterval(250)
            )
        )
        let convs = entries.map(\.0)
        let msgs = Dictionary(uniqueKeysWithValues: entries.map { ($0.0.id, $0.1) })
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: convs, messagesByConversation: msgs),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now.addingTimeInterval(600) }
        )
    }
}

@Suite("Messages Pilot PR 1 Locked Acceptance")
struct MessagesPilotPR1LockedAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func renderJSONObject<E: SmithDomainOutcomeExtras, I: Encodable & Sendable>(
        _ page: SmithPage<E, I>
    ) throws -> [String: Any] {
        let data = try SmithRenderer.renderList(page).stdout
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("Scenario 1: --direct is hidden globally from --help while host-only refusal stays exit 4")
    func scenario1_globalHiddenDirectPreservesRuntimePolicy() async throws {
        let binaryURL = try TestCLI.executable()

        for args in [["--help"], ["messages", "list", "--unread", "--help"], ["calendar", "agenda", "--help"]] {
            let help = try await TestProcess.run(executable: binaryURL, arguments: args)
            #expect(help.exitCode == 0)
            #expect(!help.stdout.contains("--direct"))
            #expect(!help.stdout.contains("--no-direct"))
        }

        let refused = try await TestProcess.run(
            executable: binaryURL,
            arguments: ["messages", "list", "--unread", "--direct"]
        )
        #expect(refused.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(refused.stdout.contains("direct_not_allowed"))
    }

    @Test("Scenario 2: Removed flags fail with exit 2, --help uses Glossary terms, and PR 1 skill drops removed flags")
    func scenario2_removedFlagsFailAndHelpUsesGlossaryTerms() async throws {
        let binaryURL = try TestCLI.executable()

        let rejectedCommands: [[String]] = [
            ["messages", "list", "--unread", "--view", "summary"],
            ["messages", "list", "--unread", "--view", "full"],
            ["messages", "list", "--unread", "--max-turn-messages", "10"],
            ["messages", "get", "chat-1", "--lines", "5"],
            ["messages", "get", "chat-1", "--turns", "5"],
            ["messages", "get", "chat-1", "--all"],
            ["messages", "react", "chat-1", "--message", "m1", "--reaction", "like", "--remove",
             "--mark-read", "false"],
            ["messages", "send", "chat-1", "--text", "hi", "--no-mark-read"],
            ["messages", "update", "chat-1", "--read", "true", "--muted", "true"],
            ["messages", "update", "chat-1"],
            ["messages", "edit", "chat-1", "--message", "m1", "--text", "hi", "--no-mark-read"],
            ["messages", "unsend", "chat-1", "--message", "m1", "--no-mark-read"],
            ["messages", "mark-read", "chat-1", "--no-mark-read"],
            ["messages", "mark-unread", "chat-1", "--mark-read"],
            ["messages", "mute", "chat-1", "--no-mark-read"],
            ["messages", "unmute", "chat-1", "--no-mark-read"],
            ["messages", "notify-anyway", "chat-1", "--no-mark-read"]
        ]
        for args in rejectedCommands {
            let run = try await TestProcess.run(executable: binaryURL, arguments: args)
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "Expected exit 2 for \(args)")
        }

        for verb in ["send", "new", "react"] {
            let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", verb, "--help"])
            #expect(help.exitCode == 0)
            #expect(help.stdout.contains("--mark-read"))
            #expect(!help.stdout.contains("--no-mark-read"))
        }

        for verb in ["get", "send", "watch", "react", "update"] {
            let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", verb, "--help"])
            #expect(help.exitCode == 0)
            #expect(!help.stdout.contains("Conversation GUID"), "Found Conversation GUID in \(verb) --help")
            #expect(!help.stdout.lowercased().contains("tapback"), "Found tapback in \(verb) --help")
        }

        let messagesSkill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/messages/SKILL.md"),
            encoding: .utf8
        )
        #expect(!messagesSkill.contains("--view"))
        #expect(!messagesSkill.contains("--max-turn-messages"))
        #expect(!messagesSkill.contains("--lines"))
        #expect(!messagesSkill.contains("--all"))
    }

    @Test("Scenario 3: Unified Message shape omits mime, keeps links/buttons, and emits memberPreview on every group")
    func scenario3_unifiedMessageShapeAndMemberPreview() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let groupID = "iMessage;+;chat-titled-10"
        let service = PilotPR1Fixtures.makeGroupService(now: now, groupID: groupID)

        let unreadRoot = try renderJSONObject(try await service.list(MessagesListOptions(unread: true)))
        let unreadFirst = try #require((unreadRoot["results"] as? [[String: Any]])?.first)
        #expect(unreadFirst["title"] as? String == "Friday Crew")
        #expect(unreadFirst["label"] == nil)
        #expect(
            unreadFirst["memberPreview"] as? String
                == "Person 1, Person 2, Person 3, Person 4, Person 5, Person 6, Person 7, Person 8, +1"
        )
        #expect(unreadFirst["participants"] == nil)
        let unreadTurns = try #require(unreadFirst["turns"] as? [[String: Any]])
        let unreadMsgs = try #require(unreadTurns.first?["messages"] as? [[String: Any]])
        let renderedMsg = try #require(unreadMsgs.first)
        #expect((renderedMsg["links"] as? [[String: Any]])?.count == 1)
        #expect((renderedMsg["buttons"] as? [[String: Any]])?.count == 1)
        let renderedAtt = try #require((renderedMsg["attachments"] as? [[String: Any]])?.first)
        #expect(renderedAtt["mime"] == nil)
        #expect(renderedAtt["fileSize"] as? Int == 4096)

        let withRoot = try renderJSONObject(try await service.list(MessagesListOptions(with: "Person 1")))
        let withFirst = try #require((withRoot["results"] as? [[String: Any]])?.first)
        #expect(withFirst["label"] == nil)
        #expect(withFirst["memberPreview"] is String)
        #expect(withFirst["participants"] == nil)
        #expect(withFirst["participantCount"] as? Int == 10)

        let threadRoot = try renderJSONObject(try await service.get(MessagesGetOptions(target: groupID)))
        let threadFirst = try #require((threadRoot["results"] as? [[String: Any]])?.first)
        #expect((threadFirst["participants"] as? [[String: Any]])?.count == 10)
        #expect(threadFirst["memberPreview"] is String)
    }

    @Test("Scenario 4: Default 3-Turn preview, get --limit Turns flag, and fixed 50-Message burst clipping")
    func scenario4_threeTurnsDefaultTurnsFlagAndBurstCap() async throws {
        let binaryURL = try TestCLI.executable()
        let threadHelp = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "get", "--help"])
        #expect(threadHelp.exitCode == 0)
        #expect(threadHelp.stdout.contains("--limit") && !threadHelp.stdout.contains("--turns"))

        let invalidTurns = try await TestProcess.run(
            executable: binaryURL,
            arguments: ["messages", "get", "chat-1", "--limit", "0"]
        )
        #expect(invalidTurns.exitCode == SmithExitCode.usageError.rawValue)

        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let fiveTurnChat = "iMessage;-;+14155550201"
        let burstChat = "iMessage;-;+14155550202"
        let service = PilotPR1Fixtures.makeTurnsAndBurstService(
            now: now,
            fiveTurnChat: fiveTurnChat,
            burstChat: burstChat
        )

        let recentPage = try await service.list(MessagesListOptions())
        let fiveTurnItem = try #require(recentPage.results.first { $0.id == fiveTurnChat })
        #expect(fiveTurnItem.turns.count == 3)

        let threadDefault = try await service.get(MessagesGetOptions(target: fiveTurnChat))
        #expect(threadDefault.results.first?.turns.count == 3)

        let burstPage = try await service.get(MessagesGetOptions(target: burstChat))
        let burstItem = try #require(burstPage.results.first)
        #expect(burstItem.turns.flatMap(\.messages).count == 50)
        #expect(burstItem.truncated == true)
        // get carries the continuation once, on line 1; the item keeps only truncated.
        #expect(burstItem.olderCursor == nil)
        #expect(burstPage.outcome.nextCursor != nil)
    }

    @Test("Scenario 5: owe defaults to 15, skips 1:1 automated senders pre-cursor without double counting")
    func scenario5_oweLimit15AndPreCursorAutomatedSkip() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let service = PilotPR1Fixtures.makeOweAutomatedSkipService(now: now)

        let page1 = try await service.list(MessagesListOptions(owe: true))
        #expect(page1.results.count == 15)
        #expect(page1.results.contains { $0.id == "iMessage;+;group-with-bot" })
        #expect(page1.outcome.warnings == ["Skipped 5 automated 1:1 Conversations."])
        let cursor = try #require(page1.outcome.nextCursor)

        let page2 = try await service.list(MessagesListOptions(owe: true, cursor: cursor))
        #expect(page2.results.map(\.id) == ["iMessage;-;+14155551098"])
        #expect(page2.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])

        let recentAll = try await service.list(MessagesListOptions(limit: 30))
        #expect(recentAll.results.count == 23)
        #expect((recentAll.outcome.warnings ?? []).isEmpty)
    }
}
