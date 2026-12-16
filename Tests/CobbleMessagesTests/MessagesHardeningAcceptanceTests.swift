import Darwin
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import SmithTestSupport
import Testing

@Suite("Messages Writes Hardening and Human Unread Acceptance")
struct MessagesHardeningAcceptanceTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-11-29T12:00:00Z") ?? Date()

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("unread includes service senders and keeps marked-unread Conversations")
    func unreadIncludesServiceSenders() async throws {
        let conversations = [
            Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1),
            Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2),
            Self.unreadChat(id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3),
            Self.unreadChat(id: "RCS;-;alerts@rbm.goog", handle: "alerts@rbm.goog", rowId: 7, minutesAgo: 4),
            Self.unreadChat(id: "iMessage;-;urn:biz:example", handle: "urn:biz:example", rowId: 6, minutesAgo: 5),
            Self.unreadChat(id: "SMS;-;777888", handle: "777888", rowId: 5, minutesAgo: 6, isMarkedUnread: true)
        ]
        let service = Self.readService(conversations: conversations)

        let defaultOut = try await service.list(MessagesListOptions(unread: true))
        #expect(defaultOut.resolvedExitCode == .success)
        #expect(defaultOut.results.map(\.id) == conversations.map(\.id))
        #expect(defaultOut.results.last?.markedUnread == true)
    }

    @Test("owe skips automated 1:1 service senders that unread still includes")
    func oweSkipsAutomatedServiceSenders() async throws {
        let now = Self.fixedNow
        let human = Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1)
        let smsft = Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2)
        let markedAuto = Self.unreadChat(
            id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3, isMarkedUnread: true
        )
        let service = Self.readService(
            conversations: [human, smsft, markedAuto],
            messages: [
                human.id: [Self.incomingMessage("m-1", in: human.id, handle: "+14155550101", now: now)],
                smsft.id: [Self.incomingMessage("m-2", in: smsft.id, handle: "898287(smsft)", now: now)],
                markedAuto.id: [Self.incomingMessage("m-3", in: markedAuto.id, handle: "54321", now: now)]
            ]
        )

        let oweDefault = try await service.list(MessagesListOptions(owe: true))
        #expect(oweDefault.results.map(\.id) == [human.id])
        #expect(oweDefault.outcome.warnings == ["Skipped 2 automated 1:1 Conversations."])
    }

    @Test("Batch verbs await a slow target in turn instead of abandoning it on a timer")
    func batchAwaitsSlowTargetSequentially() async throws {
        let chat1 = "iMessage;-;+14155550941"
        let chat2 = "iMessage;-;+14155550942"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: chat1, rowId: 1, participants: [.init(handle: "+14155550941")]),
            EngineConversationSnapshot(id: chat2, rowId: 2, participants: [.init(handle: "+14155550942")])
        ])
        let engine = FixtureMessagesWriteEngine(lateTargets: [chat1: .milliseconds(150)])
        let service = MessagesWriteService(
            writeEngine: engine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { false }
        )

        let output = try await service.update(MessagesUpdateOptions(targets: [chat1, chat2], field: .muted(true)))
        #expect(output.resolvedExitCode == .success)
        #expect(output.results.map(\.conversationId) == [chat1, chat2])
        #expect(output.results.map(\.status) == ["verified", "verified"])
        #expect(engine.actionLog == ["mute:\(chat1)", "mute:\(chat2)"])
    }

    @Test("CLI exposes new unread, owe, recent, and stop-host flags")
    func cliExposesHardeningFlags() async throws {
        let binaryURL = try TestCLI.executable()
        let checks: [([String], [String])] = [
            (["messages", "list", "--unread", "--help"], ["--limit", "--cursor", "--no-groups"]),
            (["messages", "list", "--owe", "--help"], ["--limit", "--cursor", "--no-groups"]),
            (["messages", "list", "--help"], ["--limit", "--cursor", "--since"]),
            (["stop-host", "--help"], ["--force", "--restart-messages"])
        ]
        for (args, expected) in checks {
            let output = try await TestProcess.run(executable: binaryURL, arguments: args)
            #expect(output.exitCode == 0)
            for token in expected { #expect(output.stdout.contains(token), "Missing \(token) in \(args)") }
        }
    }

    @Test("Installer smoke check, messages skill, and README cover write hardening and unread defaults")
    func installerSkillAndReadmeCoverHardening() throws {
        let installer = try String(contentsOf: repoRoot.appendingPathComponent("scripts/install-macos.sh"),
                                   encoding: .utf8)
        for token in ["permission-host.sock", "stop-host", "COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] {
            #expect(installer.contains(token), "Missing \(token) in scripts/install-macos.sh")
        }
        let tokens = ["--force", "--restart-messages"]
        for relative in ["skills/messages/references/host-and-config.md", "README.md"] {
            let text = try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
            for token in tokens { #expect(text.contains(token), "Missing \(token) in \(relative)") }
        }
    }
}

private extension MessagesHardeningAcceptanceTests {
    static func readService(
        conversations: [EngineConversationSnapshot],
        messages: [String: [EngineMessageSnapshot]] = [:]
    ) -> MessagesReadService {
        let now = fixedNow
        return MessagesReadService(
            engine: FixtureMessagesReadEngine(conversations: conversations, messagesByConversation: messages),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            now: { now }
        )
    }

    static func unreadChat(
        id: String, handle: String, rowId: Int64, minutesAgo: Double, isMarkedUnread: Bool = false
    ) -> EngineConversationSnapshot {
        EngineConversationSnapshot(
            id: id, rowId: rowId, timestamp: fixedNow.addingTimeInterval(-minutesAgo * 60),
            isUnread: true, unreadCount: 1, isMarkedUnread: isMarkedUnread,
            participants: [
                EngineParticipantSnapshot(handle: handle),
                EngineParticipantSnapshot(handle: "+14155550199", isSelf: true)
            ]
        )
    }

    static func incomingMessage(_ id: String, in chatID: String, handle: String, now: Date) -> EngineMessageSnapshot {
        EngineMessageSnapshot(
            id: id, rowId: Int64(id.count), threadId: chatID, timestamp: now.addingTimeInterval(-60),
            senderHandle: handle, isFromMe: false, text: "Invented incoming text"
        )
    }
}
