@testable import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import SQLite3
import Testing

private var slice2RepoRoot: URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private func readSlice2Source(_ relativePath: String) throws -> String {
    try String(contentsOf: slice2RepoRoot.appendingPathComponent(relativePath), encoding: .utf8)
}

private func renderJSON<E: SmithDomainOutcomeExtras, I: Encodable & Sendable>(
    _ page: SmithPage<E, I>
) throws -> String {
    let data = try SmithRenderer.renderList(page).stdout
    return try #require(String(data: data, encoding: .utf8))
}

private func makeMsg(
    id: String, rowId: Int64, chat: String, at timestamp: Date,
    from handle: String, isFromMe: Bool = false, text: String? = "hi",
    editedAt: Date? = nil, attachments: [EngineAttachmentSnapshot] = [],
    reactions: [EngineReactionSnapshot] = []
) -> EngineMessageSnapshot {
    EngineMessageSnapshot(
        id: id, rowId: rowId, threadId: chat, timestamp: timestamp, editedTimestamp: editedAt,
        senderHandle: handle, isFromMe: isFromMe, text: text, attachments: attachments, reactions: reactions
    )
}

extension MessagesCoreReadsAcceptanceTests {
    @Test("S-04: Lazy conversation paging reaches undated recent tails deterministically after dated pages")
    func s04_lazyConversationPagingAndUndatedRecentTail() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let conv1 = EngineConversationSnapshot(
            id: "iMessage;-;+14155550101", rowId: 10, timestamp: now,
            participants: [EngineParticipantSnapshot(handle: "+14155550101")]
        )
        let conv2 = EngineConversationSnapshot(
            id: "iMessage;-;+14155550102", rowId: 11, timestamp: now.addingTimeInterval(-60),
            participants: [EngineParticipantSnapshot(handle: "+14155550102")]
        )
        let undated = EngineConversationSnapshot(
            id: "iMessage;-;+14155550103", rowId: 12, timestamp: nil,
            participants: [EngineParticipantSnapshot(handle: "+14155550103")]
        )
        let engine = FixtureMessagesReadEngine(conversations: [conv1, conv2, undated], messagesByConversation: [
            conv1.id: [makeMsg(id: "m1", rowId: 1, chat: conv1.id, at: now, from: "+14155550101")],
            conv2.id: [makeMsg(id: "m2", rowId: 2, chat: conv2.id, at: now.addingTimeInterval(-60),
                               from: "+14155550102")]
        ])
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let page1 = try await service.list(MessagesListOptions(limit: 2))
        #expect(page1.results.map(\.id) == [conv1.id, conv2.id])
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try await service.list(MessagesListOptions(limit: 2, cursor: cursor))
        #expect(page2.results.map(\.id) == [undated.id])
        #expect(page2.outcome.nextCursor == nil)

        let fastReads = try readSlice2Source("Sources/CobbleMessages/Reads/LiveBeeperMessagesEngine+FastReads.swift")
        #expect(fastReads.contains("fetchThreads("))
    }

    @Test("S-05: All-age previews drop 5-day buffer, bound 3-Turn to 50 with olderCursor, order group memberPreview")
    func s05_boundedTurnPreviewEmptyPageTieAndGroupLabel() async throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000)
        let service = makeS05FixtureService(now: now)
        let (streakChat, groupChat) = ("iMessage;-;+14155550202", "iMessage;+;chat203")

        let unreadPage = try await service.list(MessagesListOptions(unread: true))
        #expect(unreadPage.results.count == 1 && !unreadPage.results[0].turns.isEmpty)
        let unreadJSON = try renderJSON(unreadPage)
        #expect(!unreadJSON.contains("windowEmpty") && !unreadJSON.contains("reactionOnly"))
        #expect(!unreadJSON.contains("automated"))

        let recentPage = try await service.list(MessagesListOptions())
        let streak = try #require(recentPage.results.first { $0.id == streakChat })
        #expect(streak.turns.flatMap(\.messages).count == 50)
        let recentJSON = try renderJSON(recentPage)
        #expect(recentJSON.contains(#""truncated":true"#) && recentJSON.contains(#""olderCursor""#))

        let group = try #require(recentPage.results.first { $0.id == groupChat })
        let preview = try #require(group.memberPreview)
        #expect(preview.hasPrefix("Alice, Bob, Carol, ") && preview.components(separatedBy: ", ").count == 4)

        let extSQL = try readSlice2Source("Sources/CobbleMessages/Reads/SQLiteChatStore+ExtendedReads.swift")
        #expect(extSQL.contains("oldestJoinDateBefore"))
    }

    private func makeS05FixtureService(now: Date) -> MessagesReadService {
        let oldDate = now.addingTimeInterval(-30 * 86_400)
        let oldChat = "iMessage;-;+14155550201"
        let streakChat = "iMessage;-;+14155550202"
        let groupChat = "iMessage;+;chat203"
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(id: "c1", displayName: "Alice", phoneHandles: ["+14155550211"]),
            ContactCard(id: "c2", displayName: "Bob", phoneHandles: ["+14155550212"]),
            ContactCard(id: "c3", displayName: "Carol", phoneHandles: ["+14155550213"]),
            ContactCard(id: "c4", displayName: "Dave", phoneHandles: ["+14155550214"])
        ])
        let streakMsgs = (1...65).map { idx in
            makeMsg(id: "s-\(idx)", rowId: Int64(idx), chat: streakChat,
                    at: now.addingTimeInterval(Double(idx - 70)), from: "+14155550202", text: "msg \(idx)")
        }
        let engine = FixtureMessagesReadEngine(
            conversations: [
                EngineConversationSnapshot(
                    id: oldChat, rowId: 1, timestamp: oldDate, isUnread: true, unreadCount: 1,
                    participants: [EngineParticipantSnapshot(handle: "+14155550201")]
                ),
                EngineConversationSnapshot(
                    id: streakChat, rowId: 2, timestamp: now,
                    participants: [EngineParticipantSnapshot(handle: "+14155550202")]
                ),
                EngineConversationSnapshot(
                    id: groupChat, rowId: 3, type: "group", timestamp: now.addingTimeInterval(-10),
                    participants: [
                        EngineParticipantSnapshot(handle: "+14155550211"),
                        EngineParticipantSnapshot(handle: "+14155550212"),
                        EngineParticipantSnapshot(handle: "+14155550213"),
                        EngineParticipantSnapshot(handle: "+14155550214")
                    ]
                )
            ],
            messagesByConversation: [
                oldChat: [makeMsg(id: "old-1", rowId: 1, chat: oldChat, at: oldDate, from: "+14155550201",
                                  text: "Old")],
                streakChat: streakMsgs,
                groupChat: [makeMsg(id: "g-1", rowId: 1, chat: groupChat, at: now.addingTimeInterval(-10),
                                    from: "+14155550214", text: "Dave spoke last")]
            ]
        )
        return MessagesReadService(engine: engine, contactResolver: ContactResolver(store: contacts))
    }
}

extension MessagesCatchUpTests {
    @Test("S-04: recent --since merges edited Conversations and drains millisecond cutoff ties cleanly")
    func s04_recentSinceHistoryChangesMergeAndTieDrain() async throws {
        let base = Date(timeIntervalSince1970: 1_765_100_000)
        let sinceISO = MessagesFormatting.timestampString(base.addingTimeInterval(-30))
        let tieA = EngineConversationSnapshot(
            id: "iMessage;-;+14155550301", rowId: 30, timestamp: base,
            participants: [EngineParticipantSnapshot(handle: "+14155550301")]
        )
        let tieB = EngineConversationSnapshot(
            id: "iMessage;-;+14155550302", rowId: 29, timestamp: base,
            participants: [EngineParticipantSnapshot(handle: "+14155550302")]
        )
        let editedOld = EngineConversationSnapshot(
            id: "iMessage;-;+14155550303", rowId: 28, timestamp: base.addingTimeInterval(-3_600),
            participants: [EngineParticipantSnapshot(handle: "+14155550303")]
        )
        let engine = FixtureMessagesReadEngine(conversations: [tieA, tieB, editedOld], messagesByConversation: [
            tieA.id: [makeMsg(id: "t1", rowId: 1, chat: tieA.id, at: base, from: "+14155550301")],
            tieB.id: [makeMsg(id: "t2", rowId: 2, chat: tieB.id, at: base, from: "+14155550302")],
            editedOld.id: [makeMsg(
                id: "e1", rowId: 3, chat: editedOld.id, at: base.addingTimeInterval(-3_600),
                from: "+14155550303", editedAt: base.addingTimeInterval(-5)
            )]
        ])
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let page1 = try await service.list(MessagesListOptions(limit: 2, since: sinceISO))
        #expect(page1.results.count == 2)
        let cursor = try #require(page1.outcome.nextCursor)
        let page2 = try await service.list(MessagesListOptions(limit: 2, since: sinceISO, cursor: cursor))
        let allIDs = Set(page1.results.map(\.id) + page2.results.map(\.id))
        #expect(allIDs == Set([tieA.id, tieB.id, editedOld.id]))
        #expect(page2.outcome.nextCursor == nil)
    }
}

extension MessagesOweLastSpeakerTests {
    @Test("S-04: owe omits nextCursor when no extra owed chat exists and isolates inline load errors")
    func s04_oweLookaheadRetractionAndErrorIsolation() async throws {
        let now = Date(timeIntervalSince1970: 1_765_200_000)
        let owed = EngineConversationSnapshot(
            id: "iMessage;-;+14155550401", rowId: 40, timestamp: now,
            participants: [EngineParticipantSnapshot(handle: "+14155550401")], lastSpeakerIsSelf: false
        )
        let answered = EngineConversationSnapshot(
            id: "iMessage;-;+14155550402", rowId: 39, timestamp: now.addingTimeInterval(-30),
            participants: [EngineParticipantSnapshot(handle: "+14155550402")], lastSpeakerIsSelf: true
        )
        let broken = EngineConversationSnapshot(
            id: "iMessage;-;+14155550403", rowId: 38, timestamp: now.addingTimeInterval(-60),
            participants: [EngineParticipantSnapshot(handle: "+14155550403")],
            loadError: ConversationInlineError(code: "load_failed", message: "boom")
        )
        let engine = FixtureMessagesReadEngine(conversations: [owed, answered, broken], messagesByConversation: [
            owed.id: [makeMsg(id: "o1", rowId: 1, chat: owed.id, at: now, from: "+14155550401", text: "Ping?")],
            answered.id: [makeMsg(id: "a1", rowId: 2, chat: answered.id, at: now.addingTimeInterval(-30),
                                  from: "+14155550499", isFromMe: true, text: "Done")]
        ])
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let page = try await service.list(MessagesListOptions(owe: true, limit: 1))
        #expect(page.results.map(\.id) == [owed.id])
        #expect(page.outcome.nextCursor == nil)

        let metadataSource = try readSlice2Source("Sources/CobbleMessages/SQLiteChatStore+Metadata.swift")
        #expect(metadataSource.contains("message_summary_info"))
    }
}

extension CLIContractMessagesAcceptanceTests {
    @Test("S-05: CLI rejects retired read flags and the removed --max-turn-messages with exit 2")
    func s05_retiredReadFlagsAndRelativeOweBudget() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-s05-cli-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let rejectedInvocations: [[String]] = [
            ["messages", "list", "--unread", "--skip-reaction-only"],
            ["messages", "list", "--unread", "--no-automated"],
            ["messages", "list", "--unread", "--include-automated"],
            ["messages", "list", "--unread", "--context-since", "24h"],
            ["messages", "list", "--unread", "--all"],
            ["messages", "list", "--unread", "--max-turn-messages", "0"],
            ["messages", "list", "--max-turn-messages", "101"],
            ["messages", "get", "+14155550101", "--max-turn-messages", "0"]
        ]
        for args in rejectedInvocations {
            let output = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(
                output.exitCode == SmithExitCode.usageError.rawValue,
                "Expected exit 2 for \(args.joined(separator: " ")), got \(output.exitCode): \(output.stdout)"
            )
        }

        let historyCommands = try readSlice2Source("Sources/cobble/MessagesHistoryCommands.swift")
        #expect(!historyCommands.contains("maxTurnMessages") && historyCommands.contains("var limit: Int?"))
    }
}

extension MessagesExtendedReadsAcceptanceTests {
    @Test("S-06: Deleted custom search layers and global search emits reactionsOmitted true")
    func s06_nativeSearchContinuationFromTargetAndGlobalOmission() async throws {
        for deleted in [
            "Sources/CobbleMessages/Reads/MessagesExtendedReadStore.swift",
            "Sources/CobbleMessages/Reads/MessagesExtendedReadModels.swift",
            "Sources/CobbleMessages/Reads/MessagesExtendedReadFilters.swift",
            "Sources/CobbleMessages/Reads/MessagesReadRequests.swift",
            "Sources/CobbleMessages/Reads/MessagesReadService+Search.swift",
            "Sources/CobbleMessages/Reads/MessagesReadService+Selection.swift",
            "Sources/CobbleMessages/Reads/MessagesReadService+Thread.swift",
            "Tests/CobbleMessagesTests/FixtureMessagesExtendedReadStore.swift",
            "Tests/CobbleMessagesTests/MessagesLatestMessageIdTests.swift"
        ] {
            #expect(!FileManager.default.fileExists(atPath: slice2RepoRoot.appendingPathComponent(deleted).path),
                    "Expected deleted file: \(deleted)")
        }

        let messagesDir = slice2RepoRoot.appendingPathComponent("Sources/CobbleMessages", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: messagesDir, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let src = try String(contentsOf: url, encoding: .utf8)
            for forbidden in [
                "hydrateCandidates", "indexedSearchRows", "MessageMetadataQuery",
                "hydrateMissingReactions", "isAutomatedHandle"
            ] {
                #expect(!src.contains(forbidden), "Stale \(forbidden) in \(url.lastPathComponent)")
            }
        }

        let chatID = "iMessage;-;+14155550601"
        let now = Date(timeIntervalSince1970: 1_765_300_000)
        let msg = makeMsg(
            id: "m-search", rowId: 1, chat: chatID, at: now, from: "+14155550601", text: "needle hit",
            reactions: [EngineReactionSnapshot(reactionKey: "laugh", participantHandle: "+14155550601")]
        )
        let engine = FixtureMessagesReadEngine(
            conversations: [EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: now,
                participants: [EngineParticipantSnapshot(handle: "+14155550601")]
            )],
            messagesByConversation: [chatID: [msg]]
        )
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let globalJSON = try renderJSON(try await service.search(MessagesSearchOptions(query: "needle")))
        #expect(globalJSON.contains(#""reactionsOmitted":true"#))
        #expect(!globalJSON.contains(#""reactions""#))

        let scopedJSON = try renderJSON(try await service.search(
            MessagesSearchOptions(query: "needle", inTarget: chatID)
        ))
        #expect(!scopedJSON.contains("reactionsOmitted"))
    }
}

extension MessagesReadsContractAcceptanceTests {
    @Test("S-06: PNG asset:// hex URLs decode directly to verified readable paths without SQLite lookup")
    func s06_hexDecodedPngAttachmentPathsWithoutSQLite() async throws {
        #expect(!(try readSlice2Source("Sources/CobbleMessages/SQLiteChatStore.swift"))
            .contains("resolveAttachmentLocalPath"))
        #expect(!(try readSlice2Source("Sources/CobbleMessages/Reads/MessagesReadEngine.swift"))
            .contains("resolveAttachmentPath"))

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("s06-sample-\(UUID().uuidString.prefix(8)).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let hexPath = Data(tempFile.path.utf8).map { String(format: "%02x", $0) }.joined()
        let chatID = "iMessage;-;+14155550610"
        let now = Date(timeIntervalSince1970: 1_765_310_000)
        let msg = makeMsg(
            id: "m-png", rowId: 1, chat: chatID, at: now, from: "+14155550610", text: nil,
            attachments: [
                EngineAttachmentSnapshot(id: "att-1", type: "img", srcURL: "asset://$accountID/\(hexPath)"),
                EngineAttachmentSnapshot(id: "att-2", type: "img", srcURL: "asset://$accountID/sticker-virtual")
            ]
        )
        let engine = FixtureMessagesReadEngine(
            conversations: [EngineConversationSnapshot(
                id: chatID, rowId: 1, timestamp: now,
                participants: [EngineParticipantSnapshot(handle: "+14155550610")]
            )],
            messagesByConversation: [chatID: [msg]]
        )
        let service = MessagesReadService(
            engine: engine, contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let page = try await service.get(MessagesGetOptions(target: chatID))
        let attachments = try #require(page.results.first?.turns.first?.messages.first?.attachments)
        #expect(attachments.first(where: { $0.id == "att-1" })?.path == tempFile.path)
        #expect(attachments.first(where: { $0.id == "att-1" })?.loading == nil)
        #expect(attachments.first(where: { $0.id == "att-2" })?.path == nil)
    }
}

extension MessagesTitleTargetTests {
    @Test("S-07: titledConversations scopes strictly to style = 43 groups and targets avoid full catalog scans")
    func s07_narrowedSingleTargetLookupStyle43AndAmbiguity() throws {
        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("s07-style43-\(UUID().uuidString.prefix(8)).db")
        defer { try? FileManager.default.removeItem(at: dbURL) }
        var handle: OpaquePointer?
        try #require(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let sql = """
            CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, display_name TEXT, style INTEGER);
            INSERT INTO chat VALUES (1, 'iMessage;+;chat-group', 'Weekend Trip', 43);
            INSERT INTO chat VALUES (2, 'iMessage;-;+14155550701', 'OneToOne Alias', 45);
            """
        try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)

        let titled = try SQLiteChatStore(databaseURL: dbURL).titledConversations()
        #expect(titled.count == 1)
        #expect(titled.first?.guid == "iMessage;+;chat-group")
        #expect(titled.first?.title == "Weekend Trip")

        let targetsSource = try readSlice2Source("Sources/CobbleMessages/Reads/MessagesReadService+Targets.swift")
        #expect(targetsSource.contains("conversations(matchingHandles:"))
    }
}

extension MessagesCoreReadsUnitTests {
    @Test("S-08: Classic tapbacks use canonical keys, custom emoji stay literal, sticker kept, full view cards")
    func s08_reactionKeysStickerDisplayAndFullViewRichCards() throws {
        for key in ["heart", "like", "dislike", "laugh", "emphasize", "question"] {
            #expect(MessagesFormatting.emoji(forReactionKey: key, isEmoji: false) == key)
        }
        #expect(MessagesFormatting.emoji(forReactionKey: "😂", isEmoji: true) == "😂")
        #expect(MessagesFormatting.emoji(forReactionKey: "❤️", isEmoji: true) == "❤️")
        #expect(MessagesFormatting.emoji(forReactionKey: "sticker", isEmoji: false) == "🖼️")

        let grouped = MessagesReadRendering.groupReactions([
            EngineReactionSnapshot(reactionKey: "laugh", participantHandle: "+14155550801", isEmoji: false),
            EngineReactionSnapshot(reactionKey: "😂", participantHandle: "+14155550802", isEmoji: true)
        ], names: ["+14155550801": "Alice", "+14155550802": "Bob"])
        try #require(grouped.count == 2)
        #expect(grouped[0].emoji == "laugh" && grouped[0].senders == ["Alice"])
        #expect(grouped[1].emoji == "😂" && grouped[1].senders == ["Bob"])

        let modelsSource = try readSlice2Source("Sources/CobbleMessages/Reads/MessagesReadModels.swift")
        #expect(modelsSource.contains("struct MessageLinkItem"))
        #expect(modelsSource.contains("struct MessageButtonItem"))
        let renderingSource = try readSlice2Source("Sources/CobbleMessages/Reads/MessagesReadRendering.swift")
        #expect(renderingSource.contains("links") && renderingSource.contains("buttons"))
    }
}
