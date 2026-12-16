import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

/// The 11-verb contract: composable `list`, half-open windows, `get` payload trims, and per-item write guards.
@Suite("Messages list and write contract")
struct MessagesListAndWriteContractTests {
    static let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    static let selfHandle = "me@example.invalid"

    static func at(_ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }

    static func message(
        _ id: String, in chat: String, row: Int64, minutesAgo: Double, from sender: String, text: String = "Invented"
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(id: id, rowId: row, threadId: chat, timestamp: at(minutesAgo),
                              senderHandle: sender, isFromMe: sender == selfHandle, text: text)
    }

    static func chat(
        _ id: String, row: Int64, latest: Double, others: [String], group: Bool = false, unread: Int = 0,
        markedUnread: Bool = false, lastSpeakerIsSelf: Bool? = nil
    ) -> EngineConversationSnapshot {
        EngineConversationSnapshot(
            id: id, rowId: row, type: group ? "group" : "single", timestamp: at(latest), isUnread: unread > 0,
            unreadCount: unread, isMarkedUnread: markedUnread,
            participants: [.init(handle: selfHandle, isSelf: true)] + others.map { .init(handle: $0) },
            lastSpeakerIsSelf: lastSpeakerIsSelf
        )
    }

    static func service(
        _ chats: [EngineConversationSnapshot], messages: [EngineMessageSnapshot]
    ) -> MessagesReadService {
        MessagesReadService(
            engine: FixtureMessagesReadEngine(
                conversations: chats, messagesByConversation: Dictionary(grouping: messages, by: \.threadId)
            ),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
    }

    // Proves --unread, --owe, --with and --no-groups intersect before the limit, in newest-first order.
    @Test("list filters combine by AND")
    func listFiltersIntersect() async throws {
        let alex = "+15550100201", sam = "+15550100202"
        let chats = [
            Self.chat("direct-alex", row: 1, latest: 5, others: [alex], unread: 1),
            Self.chat("group-alex", row: 2, latest: 4, others: [alex, sam], group: true, unread: 2),
            Self.chat("direct-sam", row: 3, latest: 3, others: [sam], unread: 1),
            Self.chat("answered-alex", row: 4, latest: 2, others: [alex], markedUnread: true, lastSpeakerIsSelf: true)
        ]
        let messages = [
            Self.message("a1", in: "direct-alex", row: 1, minutesAgo: 5, from: alex),
            Self.message("g1", in: "group-alex", row: 2, minutesAgo: 4, from: sam),
            Self.message("s1", in: "direct-sam", row: 3, minutesAgo: 3, from: sam),
            Self.message("r1", in: "answered-alex", row: 4, minutesAgo: 3, from: alex),
            Self.message("r2", in: "answered-alex", row: 5, minutesAgo: 2, from: Self.selfHandle)
        ]
        let service = Self.service(chats, messages: messages)
        let unreadWithAlex = try await service.list(.init(unread: true, with: alex))
        #expect(unreadWithAlex.results.map(\.id) == ["answered-alex", "group-alex", "direct-alex"])
        let owedWithAlex = try await service.list(.init(unread: true, owe: true, with: alex))
        #expect(owedWithAlex.results.map(\.id) == ["group-alex", "direct-alex"])
        let direct = try await service.list(.init(unread: true, owe: true, with: alex, noGroups: true))
        #expect(direct.results.map(\.id) == ["direct-alex"])
        let error = await #expect(throws: SmithError.self) { try await service.list(.init(limit: 101)) }
        #expect(error?.exitCode == .usageError)
    }

    // Proves --before is exclusive, a date-only --before covers that whole day, and an empty range exits 2.
    @Test("windows are half-open and date-only --before includes the named day")
    func halfOpenWindows() throws {
        let bound = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let window = try MessageReadWindow(since: nil, before: bound.ISO8601Format(), cursor: nil, now: Self.now)
        let atBound = Self.message("edge", in: "c", row: 1, minutesAgo: 0, from: "+15550100201")
        #expect(!window.contains(atBound))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let day = try SmithTimeParser.parseUpperBound("2026-12-15", now: Self.now, calendar: calendar)
        let dated = try MessageReadWindow(since: nil, before: "2026-12-15", cursor: nil, now: Self.now)
        #expect(dated.before == day && day == calendar.startOfDay(for: day))
        let reversed = #expect(throws: SmithError.self) {
            _ = try MessageReadWindow(since: "2026-12-15", before: "2026-12-14", cursor: nil, now: Self.now)
        }
        #expect(reversed?.exitCode == .usageError)
    }

    // Proves a bounded list keys each Conversation by its latest Message inside the window: A (incoming at 10,
    // self at 20) is owed inside [8, 15) and sorts behind B (incoming at 11); C's only Message is outside.
    @Test("list --before keys Conversations by in-window activity, not their newest Message")
    func boundedListUsesInWindowActivity() async throws {
        let peer = "+15550100211"
        let chats = [
            Self.chat("A", row: 1, latest: 20, others: [peer], lastSpeakerIsSelf: true),
            Self.chat("B", row: 2, latest: 11, others: ["+15550100212"]),
            Self.chat("C", row: 3, latest: 4, others: ["+15550100213"])
        ]
        // Minutes ago, so "at 10" is 90 minutes ago against a 100-minute clock.
        let messages = [
            Self.message("a-in", in: "A", row: 1, minutesAgo: 90, from: peer),
            Self.message("a-me", in: "A", row: 2, minutesAgo: 80, from: Self.selfHandle),
            Self.message("b-in", in: "B", row: 3, minutesAgo: 89, from: "+15550100212"),
            Self.message("c-in", in: "C", row: 4, minutesAgo: 96, from: "+15550100213")
        ]
        let service = Self.service(chats, messages: messages)
        let since = Self.at(92).ISO8601Format(), before = Self.at(85).ISO8601Format()
        let page = try await service.list(.init(owe: true, since: since, before: before))
        #expect(page.results.map(\.id) == ["B", "A"])
    }

    // Proves automated 1:1 senders skipped after a full page are still counted when no further result exists,
    // including an all-automated empty result.
    @Test("list --owe keeps the trailing automated skip count on an exact full page and an empty page")
    func oweTrailingSkipCount() async throws {
        let person = "+15550100221"
        // The person is newest, so both automated senders come after the page is already full.
        let chats = [
            Self.chat("person", row: 1, latest: 1, others: [person]),
            Self.chat("code-1", row: 2, latest: 2, others: ["12345"]),
            Self.chat("code-2", row: 3, latest: 3, others: ["67890"])
        ]
        let messages = [
            Self.message("p", in: "person", row: 1, minutesAgo: 1, from: person),
            Self.message("c1", in: "code-1", row: 2, minutesAgo: 2, from: "12345"),
            Self.message("c2", in: "code-2", row: 3, minutesAgo: 3, from: "67890")
        ]
        let full = try await Self.service(chats, messages: messages).list(.init(owe: true, limit: 1))
        #expect(full.results.map(\.id) == ["person"] && full.outcome.nextCursor == nil)
        #expect(full.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])
        let empty = try await Self.service(Array(chats.dropFirst()), messages: messages).list(.init(owe: true))
        #expect(empty.results.isEmpty && empty.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])
    }

    // Proves the one-shot byte budget keeps whole items and moves the rest behind a cursor.
    @Test("pages keep whole items inside the byte budget")
    func byteBudget() throws {
        let items = (0..<5).map { ["text": String(repeating: "x", count: 100 + $0)] }
        #expect(try MessagesReadService.fitting(items, budget: 250).count == 2)
        #expect(try MessagesReadService.fitting(items).count == 5)
        let error = #expect(throws: SmithError.self) { _ = try MessagesReadService.fitting(items, budget: 10) }
        #expect(error?.code == "page_too_large")
    }

    // Proves get drops type, participantCount, olderCursor and redundant unread, keeping the current roster.
    @Test("get trims list-only and redundant fields")
    func getPayloadTrims() async throws {
        let peer = "+15550100231"
        var chat = Self.chat("trimmed", row: 1, latest: 1, others: [peer], unread: 2)
        chat.timestamp = Self.at(1)
        let messages = (0..<60).map {
            Self.message("m\($0)", in: "trimmed", row: Int64($0 + 1), minutesAgo: Double(120 - $0), from: peer)
        }
        let page = try await Self.service([chat], messages: messages).get(.init(target: "trimmed"))
        let item = try #require(page.results.first)
        #expect(item.type == nil && item.participantCount == nil && item.olderCursor == nil)
        #expect(item.unread == nil && item.unreadCount == 2 && item.truncated == true)
        #expect(item.participants?.map(\.handle) == [Self.selfHandle, peer] && page.outcome.nextCursor != nil)
        let listed = try #require(try await Self.service([chat], messages: messages).list().results.first)
        #expect(listed.type == "single" && listed.participantCount == 2 && listed.olderCursor != nil)
    }
}

/// Per-item write guards.
extension MessagesListAndWriteContractTests {
    static let chatID = "iMessage;-;+15550100241"

    static func writes(_ engine: FixtureMessagesWriteEngine) -> MessagesWriteService {
        MessagesWriteService(
            writeEngine: engine,
            readEngine: FixtureMessagesReadEngine(conversations: [.init(id: chatID)]),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )
    }

    // Proves --expect-latest is rechecked before every item: a Message arriving after the first verified item
    // stops the rest as not_sent with the guard reason, and cleanup never runs on a partial send.
    @Test("send rechecks --expect-latest before each item and skips cleanup after a partial send")
    func expectLatestPerItem() async throws {
        let unseen = [SmithErrorMessagePreview(id: "late", timestamp: "now", sender: "peer", text: "wait")]
        let engine = FixtureMessagesWriteEngine(unreadByConversation: [Self.chatID: true],
                                                unseenByConversation: [Self.chatID: unseen], unseenAfterSends: 1)
        let page = try await Self.writes(engine).send(.init(target: Self.chatID, texts: ["One", "Two"],
                                                             markRead: true, expectLatest: "m-1"))
        #expect(page.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(page.results.map(\.status) == ["verified", "not_sent"])
        #expect(page.results[1].warning == "new_messages_arrived" && page.results[1].retrySafe == true)
        #expect(engine.sendCalls.count == 1 && engine.readReceiptCalls.isEmpty)
    }

    // Proves cleanup runs once, after every item verified, and lands on the final receipt.
    @Test("send runs read cleanup once after the last verified item")
    func cleanupOnce() async throws {
        let engine = FixtureMessagesWriteEngine(unreadByConversation: [Self.chatID: true])
        let page = try await Self.writes(engine).send(.init(target: Self.chatID, texts: ["One", "Two"], markRead: true))
        #expect(page.results.map(\.status) == ["verified", "verified"])
        #expect(page.results[0].markedRead == nil && page.results[1].markedRead == true)
        #expect(engine.readReceiptCalls == [Self.chatID])
    }

    // Proves new stops with candidates instead of guessing when several direct Conversations match one Handle.
    @Test("new exits 10 with candidates when several direct Conversations match")
    func newAmbiguousDirect() async throws {
        let engine = FixtureMessagesWriteEngine(matchingSnapshotsQueue: [[
            .init(conversationId: "iMessage;-;+15550100251"), .init(conversationId: "SMS;-;+15550100251")
        ]])
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.writes(engine).createConversation(.init(recipients: ["+15550100251"], text: "Hi"))
        }
        #expect(error?.exitCode == .ambiguousTarget && error?.candidates?.count == 2)
        #expect(engine.sendCalls.isEmpty)
    }

    // Proves an explicit --mark-read with --remove is refused before anything is resolved or dispatched.
    @Test("react --remove refuses an explicit cleanup value")
    func removeRejectsCleanup() async throws {
        let engine = FixtureMessagesWriteEngine()
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.writes(engine).react(.init(target: Self.chatID, messageId: "m", reaction: "like",
                                                          remove: true, markRead: false))
        }
        #expect(error?.exitCode == .usageError && engine.actionLog.isEmpty)
    }
}

/// `chat.db` keys for bounded lists.
extension MessagesListAndWriteContractTests {
    // Proves legacy seconds and nanoseconds rows compare on one clock: B (700M seconds stored as nanoseconds)
    // must not outrank A (800M seconds) just because its raw value is larger.
    @Test("windowActivity normalizes mixed second and nanosecond dates before the maximum")
    func windowActivityNormalizesUnits() throws {
        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        INSERT INTO chat VALUES (1, 'A'), (2, 'B');
        INSERT INTO chat_message_join VALUES (1, 1, 800000000), (1, 2, 600000000000000000),
                                             (2, 3, 700000000000000000);
        """)
        defer { database.remove() }
        let activity = try database.store.windowActivity(
            since: nil, before: Date(timeIntervalSinceReferenceDate: 900_000_000)
        )
        let ordered = activity.sorted { $0.latest > $1.latest }
        #expect(ordered.map(\.id) == ["A", "B"])
        #expect(ordered.first?.latest == Date(timeIntervalSinceReferenceDate: 800_000_000))
        let bounded = try database.store.windowActivity(
            since: Date(timeIntervalSinceReferenceDate: 650_000_000),
            before: Date(timeIntervalSinceReferenceDate: 750_000_000)
        )
        #expect(bounded.map(\.id) == ["B"])
    }
}
