import SmithTestSupport
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Testing

@Suite("Messages core reads unit rules")
struct MessagesCoreReadsUnitTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()
    private static let selfHandle = "+14155550199"

    private static var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return calendar
    }

    @Test("Idle timeout durations parse s/m/h/d and never, and reject anything else")
    func idleTimeoutDurations() {
        #expect(SmithDurationParser.idleTimeoutSeconds("30s")?.seconds == 30)
        #expect(SmithDurationParser.idleTimeoutSeconds("15m")?.seconds == 900)
        #expect(SmithDurationParser.idleTimeoutSeconds("2h")?.seconds == 7200)
        #expect(SmithDurationParser.idleTimeoutSeconds("1d")?.seconds == 86_400)
        #expect(SmithDurationParser.idleTimeoutSeconds("never") != nil)
        #expect(SmithDurationParser.idleTimeoutSeconds("never")?.seconds == nil)
        #expect(SmithDurationParser.idleTimeoutSeconds("10x") == nil)
        #expect(SmithDurationParser.idleTimeoutSeconds("m") == nil)
        #expect(SmithConfig(writeHostIdleSeconds: 42).resolvedWriteHostIdleSeconds == 42)
    }

    @Test("Invalid idle timeout in config fails load with invalid_config usage error")
    func invalidIdleTimeoutFailsLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cobble-unit-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"messages":{"writeHostIdleTimeout":"5 minutes"}}"#.utf8).write(to: url)
        let registry = DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        let error = #expect(throws: SmithError.self) { _ = try SmithConfigLoader.load(from: url, registry: registry) }
        #expect(error?.code == "invalid_config")
        #expect(error?.exitCode == .usageError)
    }

    @Test("Listed empty arrays survive encoding while unlisted empties, nulls and false are omitted")
    func emptyArrayPreservation() throws {
        let item = ConversationReadItem(id: "chat-1", type: "single", participants: [], turns: [])
        let data = try SmithJSON.encode(
            SmithResponseEnvelope(meta: SmithMeta(command: "test"), results: [item]),
            preservingEmptyArraysFor: ["turns"]
        )
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let first = (root?["results"] as? [[String: Any]])?.first
        #expect((first?["turns"] as? [Any])?.isEmpty == true)
        #expect(first?["participants"] == nil)
        #expect(first?["title"] == nil)
        #expect(first?["unread"] == nil)
    }

    @Test("Time parser handles relative, keyword, date, and naive or zoned ISO values")
    func timeParserForms() throws {
        let now = Self.fixedNow
        let calendar = Self.newYork
        #expect(try MessagesTimeParser.parse("20m", now: now) == now.addingTimeInterval(-1200))
        #expect(try MessagesTimeParser.parse("2w", now: now) == now.addingTimeInterval(-1_209_600))
        let today = try MessagesTimeParser.parse("today", now: now, calendar: calendar)
        #expect(today == ISO8601DateFormatter().date(from: "2026-11-29T05:00:00Z"))
        let yesterday = try MessagesTimeParser.parse("yesterday", now: now, calendar: calendar)
        #expect(yesterday == ISO8601DateFormatter().date(from: "2026-11-28T05:00:00Z"))
        let day = try MessagesTimeParser.parse("2026-11-01", now: now, calendar: calendar)
        #expect(day == ISO8601DateFormatter().date(from: "2026-11-01T04:00:00Z"))
        let naive = try MessagesTimeParser.parse("2026-11-20T09:30:00", now: now, calendar: calendar)
        #expect(naive == ISO8601DateFormatter().date(from: "2026-11-20T14:30:00Z"))
        let zoned = try MessagesTimeParser.parse("2026-11-20T09:30:00Z", now: now, calendar: calendar)
        #expect(zoned == ISO8601DateFormatter().date(from: "2026-11-20T09:30:00Z"))
        let error = #expect(throws: SmithError.self) { _ = try MessagesTimeParser.parse("soonish", now: now) }
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode == .usageError)
    }

    @Test("Automated Handles: short codes, NANP toll-free, RBM, urn:biz; ordinary numbers and email are not")
    func automatedHandleClassification() {
        for handle in ["54321", "123456", "+18005550199", "8885550123", "alerts@rbm.goog", "urn:biz:example-shop"] {
            #expect(MessagesFormatting.isAutomatedHandle(handle), "\(handle)")
        }
        for handle in ["+14155550101", "1234", "1234567", "+18015550100", "friend@example.com"] {
            #expect(!MessagesFormatting.isAutomatedHandle(handle), "\(handle)")
        }
    }

    @Test("Tapback keys map to emoji and custom emoji pass verbatim")
    func reactionEmoji() {
        #expect(MessagesFormatting.emoji(forReactionKey: "emphasize", isEmoji: false) == "‼️")
        #expect(MessagesFormatting.emoji(forReactionKey: "🎉", isEmoji: true) == "🎉")
    }

    @Test("Cursor round-trips and rejects tampered tokens")
    func cursorRoundTrip() throws {
        let cursor = MessagesCursor(timestampMs: 1_700_000_000_000, rowId: 7)
        #expect(try MessagesCursor(token: cursor.token) == cursor)
        #expect(cursor.precedes(MessagesCursor(timestampMs: 1_700_000_000_000, rowId: 6)))
        #expect(!cursor.precedes(MessagesCursor(timestampMs: 1_700_000_000_000, rowId: 7)))
        let error = #expect(throws: SmithError.self) { _ = try MessagesCursor(token: "not-a-cursor") }
        #expect(error?.exitCode == .usageError)
    }

    @Test("skip-reaction-only never hides a marked-unread Conversation")
    func skipReactionOnlyKeepsMarkedUnread() async throws {
        let marked = Self.conversation("chat-marked", minutesAgo: 5, isMarkedUnread: true, reactionOnly: true)
        let reacted = Self.conversation("chat-reacted", minutesAgo: 10, reactionOnly: true)
        let engine = FixtureMessagesReadEngine(conversations: [marked, reacted])
        let output = try await Self.service(engine).unread(MessagesReadOptions(skipReactionOnly: true))
        #expect(output.results.map(\.id) == ["chat-marked"])
        #expect(output.results[0].markedUnread == true)
        #expect(output.results[0].reactionOnly == nil)
    }

    @Test("A Reaction action after the other party's Message does not make self the last speaker")
    func reactionsNeverChangeLastSpeaker() async throws {
        let chat = Self.conversation("chat-owe", minutesAgo: 1)
        let messages = [
            Self.message("m1", in: chat.id, minutesAgo: 3, fromMe: false),
            Self.message("m2", in: chat.id, minutesAgo: 1, fromMe: true, isAction: true)
        ]
        let engine = FixtureMessagesReadEngine(conversations: [chat], messagesByConversation: [chat.id: messages])
        let output = try await Self.service(engine).owe()
        #expect(output.results.map(\.id) == ["chat-owe"])
        #expect(output.results[0].turns.count == 1)
    }

    @Test("Conversation with no Messages inside the context window emits empty turns and windowEmpty")
    func windowEmptyWhenContextHasNoMessages() async throws {
        let chat = Self.conversation("chat-quiet", minutesAgo: 60)
        let old = [Self.message("old", in: chat.id, minutesAgo: 60 * 24 * 3, fromMe: false)]
        let engine = FixtureMessagesReadEngine(conversations: [chat], messagesByConversation: [chat.id: old])
        let output = try await Self.service(engine).recent(MessagesReadOptions(contextSince: "1d"))
        #expect(output.results[0].windowEmpty == true)
        #expect(output.results[0].turns.isEmpty)
    }

    @Test("A zero limit is a usage error")
    func zeroLimitRejected() async {
        let error = await #expect(throws: SmithError.self) {
            _ = try await Self.service(FixtureMessagesReadEngine()).recent(MessagesReadOptions(limit: 0))
        }
        #expect(error?.exitCode == .usageError)
    }

    private static func service(_ engine: FixtureMessagesReadEngine) -> MessagesReadService {
        let now = fixedNow
        return MessagesReadService(
            engine: engine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
    }

    private static func conversation(
        _ id: String,
        minutesAgo: Double,
        isMarkedUnread: Bool = false,
        reactionOnly: Bool = false
    ) -> EngineConversationSnapshot {
        EngineConversationSnapshot(
            id: id,
            rowId: Int64(id.count),
            timestamp: fixedNow.addingTimeInterval(-minutesAgo * 60),
            isUnread: true,
            unreadCount: 1,
            isMarkedUnread: isMarkedUnread,
            lastActivityIsReactionOnly: reactionOnly,
            participants: [
                EngineParticipantSnapshot(handle: "+14155550111"),
                EngineParticipantSnapshot(handle: selfHandle, isSelf: true)
            ]
        )
    }

    private static func message(
        _ id: String,
        in chatID: String,
        minutesAgo: Double,
        fromMe: Bool,
        isAction: Bool = false
    ) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id,
            rowId: Int64(id.utf8.reduce(0) { $0 + Int($1) }),
            threadId: chatID,
            timestamp: fixedNow.addingTimeInterval(-minutesAgo * 60),
            senderHandle: fromMe ? selfHandle : "+14155550111",
            isFromMe: fromMe,
            text: isAction ? nil : "Invented text",
            isAction: isAction
        )
    }
}
