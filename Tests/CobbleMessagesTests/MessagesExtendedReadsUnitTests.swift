import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Testing

struct MessagesExtendedReadsUnitTests {
    @Test func threadLinesBeforeFromAndCursorPaginateTimestampTies() async throws {
        let service = makeService()
        let first = try await service.thread(MessagesThreadOptions(
            target: "(202) 555-0101", lines: 1, before: "1h", from: "target"
        ))
        #expect(first.results.flatMap(\.turns).flatMap(\.messages).map(\.id) == ["same-later"])
        let cursor = try #require(first.outcome.nextCursor)
        let second = try await service.thread(MessagesThreadOptions(
            target: "(202) 555-0101", lines: 1, before: "1h", from: "target", cursor: cursor
        ))
        #expect(second.results.flatMap(\.turns).flatMap(\.messages).map(\.id) == ["same-earlier"])
    }

    @Test func threadDefaultsKeepCompleteAllAgeTurns() async throws {
        let service = makeService()
        let recent = try await service.thread(MessagesThreadOptions(target: "chat-alpha"))
        #expect(recent.results.first?.turns.map { $0.messages.map(\.id) } == [
            ["archived", "same-earlier", "same-later"], ["latest"]
        ])
        let all = try await service.thread(MessagesThreadOptions(target: "chat-alpha", all: true))
        #expect(all.results.first?.turns.first?.messages.first?.id == "archived")
        #expect(all.outcome.nextCursor == nil)
    }

    @Test func threadSenderFilterPreservesTurnsSeparatedByAnotherSpeaker() async throws {
        let chat = EngineConversationSnapshot(id: "chat-alpha")
        let messages = [
            message("question", row: 1, age: 30),
            message("reply", row: 2, age: 20, selfSent: true),
            message("follow-up", row: 3, age: 10)
        ]
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [chat], messagesByConversation: [chat.id: messages]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .denied)),
            now: { Self.stamp }
        )
        let result = try await service.thread(MessagesThreadOptions(target: chat.id, lines: 2, from: "others"))
        #expect(result.results.first?.turns.map { $0.messages.map(\.id) } == [["question"], ["follow-up"]])
    }

    @Test func searchRendersStandaloneSenderReactionAndAttachmentAndDeduplicatesParticipants() async throws {
        let result = try await makeService().search(MessagesSearchOptions(
            query: "RECEIPT", inTarget: "chat-alpha", from: "target", mediaOnly: true, view: .full
        ))
        let hit = try #require(result.results.first)
        #expect(result.results.count == 1)
        #expect(hit.message.from?.handle == Self.handle)
        #expect(hit.message.reactions == [MessageReactionGroup(count: 1, emoji: "like", senders: [Self.handle])])
        #expect(hit.message.attachments?.first?.id == "file")
        #expect(hit.participants?.map(\.id) == [Self.handle])
    }

    @Test func searchReportsDecodeAndConversationFailuresAlongsideResults() async throws {
        let service = makeService(includeFailures: true)
        let result = try await service.search(MessagesSearchOptions(query: "receipt"))
        #expect(result.resolvedExitCode == .success)
        #expect(result.outcome.warnings?.count == 2)
        #expect(result.results.map(\.message.id) == ["latest", "same-later", "same-earlier", "archived"])
    }

    @Test func searchRejectsBlankQueryUnscopedTargetAndInvalidCursor() async {
        let service = makeService()
        for options in [
            MessagesSearchOptions(query: " "),
            MessagesSearchOptions(query: "receipt", from: "target"),
            MessagesSearchOptions(query: "receipt", limit: 0),
            MessagesSearchOptions(query: "receipt", cursor: "invalid")
        ] {
            let error = await #expect(throws: SmithError.self) { try await service.search(options) }
            #expect(error?.exitCode == .usageError)
        }
    }

    @Test func whoDistinguishesMissingNameAndDeniedContactsFromRawHandleLookup() async throws {
        let missing = await #expect(throws: SmithError.self) { try await makeService().who(query: "No Match") }
        #expect(missing?.code == "contact_not_found")
        #expect(missing?.exitCode == .notFound)

        let service = makeService(contacts: .denied)
        let denied = await #expect(throws: SmithError.self) { try await service.who(query: "No Match") }
        #expect(denied?.missingPermission == "contacts")
        #expect(denied?.exitCode == .permissionOrGuardBlocked)
        let found = try await service.who(query: "202-555-0101")
        #expect(found.results.map(\.id) == ["chat-alpha"])
        #expect(found.extras.contactsAccess == "denied")
    }
}

private extension MessagesExtendedReadsUnitTests {
    static let handle = "+12025550101"
    static let stamp = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func makeService(
        contacts: ContactsAccessStatus = .granted, includeFailures: Bool = false
    ) -> MessagesReadService {
        let alpha = EngineConversationSnapshot(
            id: "chat-alpha", participants: [EngineParticipantSnapshot(handle: Self.handle)]
        )
        let error = ConversationInlineError(code: "test_failure", message: "A fixture could not be read.")
        let beta = EngineConversationSnapshot(id: "chat-beta", loadError: includeFailures ? error : nil)
        var messages = [
            message("archived", row: 1, age: 8 * 86_400),
            message("same-earlier", row: 2, age: 3600),
            message("same-later", row: 3, age: 3600, media: true),
            message("latest", row: 4, age: 0, selfSent: true)
        ]
        if includeFailures {
            messages.append(EngineMessageSnapshot(
                id: "unreadable", rowId: 5, threadId: alpha.id, timestamp: Self.stamp,
                senderHandle: Self.handle, isFromMe: false, decodeError: error
            ))
        }
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: [alpha, beta], messagesByConversation: [alpha.id: messages]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: contacts)),
            now: { Self.stamp }
        )
    }

    func message(
        _ id: String, row: Int64, age: TimeInterval, media: Bool = false, selfSent: Bool = false,
        threadID: String = "chat-alpha"
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: row, threadId: threadID, timestamp: Self.stamp.addingTimeInterval(-age),
            senderHandle: selfSent ? "self@example.test" : Self.handle, isFromMe: selfSent, text: "Receipt",
            attachments: media ? [
                EngineAttachmentSnapshot(id: "file", type: "file", srcURL: "file:///tmp/sample-receipt.pdf")
            ] : [],
            reactions: media ? [EngineReactionSnapshot(reactionKey: "like", participantHandle: Self.handle)] : []
        )
    }

}

extension MessagesExtendedReadsUnitTests {
    @Test("Native search follows empty pages until lookahead can attach to readable Conversations")
    func searchSkipsEmptyPagesAndCountsOnlyAttachedHits() async throws {
        let engine = LiveBeeperMessagesEngine()
        let referenceDate: Int64 = 800_000_000_000_000_000
        let window = try MessageReadWindow(since: nil, before: nil, cursor: nil, now: Self.stamp)
        let request = FastSearchRequest(
            selection: SearchSelection(query: "receipt", window: window, sender: .init(), mediaOnly: false),
            target: nil, limit: 1
        )
        var cursors: [String?] = []
        let result = try await engine.collectSearchHits(request, loadPage: { cursor in
            cursors.append(cursor)
            switch cursors.count {
            case 1:
                return ([], "\(referenceDate),5")
            case 2:
                return ([message("missing-chat", row: 4, age: 0, threadID: "missing"),
                         message("valid-newest", row: 2, age: 1)], "\(referenceDate),2")
            default:
                return ([message("valid-older", row: 1, age: 2)], "\(referenceDate),1")
            }
        }, loadConversation: { id in
            id == "missing" ? nil : EngineConversationSnapshot(id: id)
        })
        #expect(cursors == [nil, "\(referenceDate),5", "\(referenceDate),2"])
        #expect(result.hits.map(\.message.id) == ["valid-newest", "valid-older"])
        #expect(result.warnings.count == 1)
    }

    @Test("Scoped search keeps exact target senders within a group and projects cards only in full view")
    func scopedSearchIsolatesSenderAndProjectsRichCards() async throws {
        let target = "+12025550101"
        let other = "+12025550102"
        let chat = EngineConversationSnapshot(
            id: "iMessage;+;group", type: "group", participants: [.init(handle: target), .init(handle: other)]
        )
        let link = MessageLinkItem(url: "https://example.invalid/card", title: "Menu")
        let button = MessageButtonItem(label: "View", url: "https://example.invalid/menu")
        let messages = [
            EngineMessageSnapshot(
                id: "card", rowId: 1, threadId: chat.id, timestamp: Self.stamp,
                senderHandle: "(202) 555-0101", isFromMe: false, text: "Receipt", links: [link], buttons: [button]
            ),
            EngineMessageSnapshot(
                id: "other", rowId: 2, threadId: chat.id, timestamp: Self.stamp,
                senderHandle: other, isFromMe: false, text: "Receipt"
            )
        ]
        let service = MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: [chat], messagesByConversation: [chat.id: messages]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted))
        )
        let full = try await service.search(.init(query: "receipt", inTarget: target, from: "target", view: .full))
        #expect(full.results.map(\.message.id) == ["card"])
        #expect(full.results.first?.message.links == [link] && full.results.first?.message.buttons == [button])
        let summary = try await service.search(.init(query: "receipt", inTarget: target, from: "target"))
        #expect(summary.results.first?.message.links == nil && summary.results.first?.message.buttons == nil)

        let buttonOnly = EngineMessageSnapshot(
            id: "button-only", rowId: 3, threadId: chat.id, timestamp: Self.stamp,
            senderHandle: other, isFromMe: false, buttons: [button]
        )
        let remapped = LiveBeeperMessagesEngine().withRealRowId(buttonOnly, rowId: 4)
        #expect(remapped.rowId == 4 && remapped.buttons == [button])
        let watch = WatchFrameMapper.messageItem(remapped, names: [:])
        #expect(watch.text == nil && watch.buttons == [button])
    }
}
