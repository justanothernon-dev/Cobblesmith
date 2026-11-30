import Darwin
import Foundation
import GrannyCore
import GrannyMessages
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

    @Test("unread hides automated threads including (smsft) by default, keeps markedUnread, reports automatedHidden")
    func unreadDefaultHumanFilterAndIncludeAutomated() async throws {
        let conversations = [
            Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1),
            Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2),
            Self.unreadChat(id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3),
            Self.unreadChat(id: "RCS;-;alerts@rbm.goog", handle: "alerts@rbm.goog", rowId: 7, minutesAgo: 4),
            Self.unreadChat(id: "iMessage;-;urn:biz:example", handle: "urn:biz:example", rowId: 6, minutesAgo: 5),
            Self.unreadChat(id: "SMS;-;777888", handle: "777888", rowId: 5, minutesAgo: 6, isMarkedUnread: true)
        ]
        let service = Self.readService(conversations: conversations)

        let defaultOut = try await service.unread(MessagesReadOptions())
        #expect(defaultOut.exitCode == .success)
        #expect(defaultOut.results.map(\.id) == ["iMessage;-;+14155550101", "SMS;-;777888"])
        #expect(defaultOut.meta.automatedHidden == 4)

        let includedOut = try await service.unread(MessagesReadOptions(includeAutomated: true))
        #expect(includedOut.results.count == 6)
        #expect(includedOut.meta.automatedHidden == nil)

        let zeroHiddenOut = try await Self.readService(conversations: [conversations[0]]).unread(MessagesReadOptions())
        #expect(zeroHiddenOut.meta.automatedHidden == nil)
    }

    @Test("owe hides automated threads including (smsft), keeps markedUnread, and reports non-zero automatedHidden")
    func oweHidesAutomatedKeepsMarkedUnreadAndReportsAutomatedHidden() async throws {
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

        let oweDefault = try await service.owe(MessagesReadOptions())
        #expect(oweDefault.results.map(\.id) == [human.id, markedAuto.id])
        #expect(oweDefault.meta.automatedHidden == 1)

        let oweAll = try await service.owe(MessagesReadOptions(includeAutomated: true))
        #expect(oweAll.results.count == 3)
        #expect(oweAll.meta.automatedHidden == nil)
    }

    @Test("recent keeps automated threads by default and hides them with noAutomated")
    func recentDefaultIncludesAutomatedAndSupportsNoAutomated() async throws {
        let conversations = [
            Self.unreadChat(id: "iMessage;-;+14155550101", handle: "+14155550101", rowId: 10, minutesAgo: 1),
            Self.unreadChat(id: "SMS;-;898287(smsft)", handle: "898287(smsft)", rowId: 9, minutesAgo: 2),
            Self.unreadChat(id: "SMS;-;54321", handle: "54321", rowId: 8, minutesAgo: 3)
        ]
        let service = Self.readService(conversations: conversations)

        let defaultOut = try await service.recent(MessagesReadOptions())
        #expect(defaultOut.results.count == 3)
        #expect(defaultOut.meta.automatedHidden == nil)

        let humanOnlyOut = try await service.recent(MessagesReadOptions(noAutomated: true))
        #expect(humanOnlyOut.results.map(\.id) == ["iMessage;-;+14155550101"])
        #expect(humanOnlyOut.meta.automatedHidden == 2)
    }

    @Test("Batch verbs time out a stalled target as failed and continue to remaining targets")
    func batchPerTargetTimeoutContinuesToNextTarget() async throws {
        let chat1 = "iMessage;-;+14155550941"
        let chat2 = "iMessage;-;+14155550942"
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(id: chat1, rowId: 1, participants: [.init(handle: "+14155550941")]),
            EngineConversationSnapshot(id: chat2, rowId: 2, participants: [.init(handle: "+14155550942")])
        ])
        let service = MessagesAdvancedWriteService(
            writeEngine: FixtureMessagesAdvancedWriteEngine(stalledTargets: [chat1]),
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureWriteHostRuntime(),
            batchTargetTimeout: .milliseconds(120)
        )

        let output = try await service.mute(MessagesBatchTargetOptions(targets: [chat1, chat2]))
        #expect(output.exitCode != .success)
        #expect(output.results.count == 2)
        #expect(output.results[0].conversationId == chat1)
        #expect(output.results[0].status == "failed")
        #expect(output.results[0].error?.message.lowercased().contains("timed out") == true)
        #expect(output.results[1].conversationId == chat2)
        #expect(output.results[1].status == "verified")
    }

    @Test("CLI exposes new unread, owe, recent, and stop-host flags")
    func cliExposesHardeningFlags() throws {
        let binaryURL = try Self.locateGrannyExecutable(repoRoot: repoRoot)
        let checks: [([String], [String])] = [
            (["messages", "unread", "--help"], ["--include-automated"]),
            (["messages", "owe", "--help"], ["--include-automated"]),
            (["messages", "recent", "--help"], ["--no-automated"]),
            (["stop-host", "--help"], ["--force", "--restart-messages"])
        ]
        for (args, expected) in checks {
            let output = try Self.runCLI(executable: binaryURL, arguments: args)
            #expect(output.exitCode == 0)
            for token in expected { #expect(output.stdout.contains(token), "Missing \(token) in \(args)") }
        }
    }

    @Test("Installer smoke check, texting skill, and README cover write hardening and unread defaults")
    func installerSkillAndReadmeCoverHardening() throws {
        let installer = try String(contentsOf: repoRoot.appendingPathComponent("scripts/install-macos.sh"),
                                   encoding: .utf8)
        for token in ["permission-host.sock", "stop-host", "GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] {
            #expect(installer.contains(token), "Missing \(token) in scripts/install-macos.sh")
        }
        let tokens = ["--include-automated", "--no-automated", "--force", "--restart-messages"]
        for relative in ["skills/texting/SKILL.md", "README.md"] {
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

    static func locateGrannyExecutable(repoRoot: URL) throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["swift", "build", "--product", "granny"]
        proc.currentDirectoryURL = repoRoot
        try proc.run()
        proc.waitUntilExit()
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func runCLI(executable: URL, arguments: [String]) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: outPipe.fileHandleForReading.readDataToEndOfFile(),
                                                  encoding: .utf8) ?? "")
    }
}
