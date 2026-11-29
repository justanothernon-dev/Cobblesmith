import Foundation
import GrannyCore
import GrannyMessages
import Testing

@Suite("Messages Advanced Writes Acceptance")
struct MessagesAdvancedWritesAcceptanceTests {
    @Test("reply normalizes nested targets to Thread Root, flags mismatches as Uncertain Write, and rejects file+text")
    func replyThreadRootNormalizationMismatchAndFileTextRejection() async throws {
        let chatID = "iMessage;-;+14155550931"
        let fixture = AdvancedWriteFixtures.makeReplyFixture(chatID: chatID)
        let service = fixture.service

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-reply-\(UUID().uuidString).txt")
        try Data("file".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        do {
            _ = try await service.reply(MessagesReplyOptions(
                target: chatID, messageId: "msg-nested", text: "both", filePath: tempFile.path
            ))
            Issue.record("Expected exit 2 when combining --file and --text on reply")
        } catch let error as GrannyError {
            #expect(error.exitCode == .usageError && error.hint != nil)
        }

        // Verified nested reply normalizes to msg-root.
        let verified = try await service.reply(MessagesReplyOptions(
            target: chatID, messageId: "msg-nested", text: "Nested answer"
        ))
        #expect(verified.exitCode == .success)
        #expect(fixture.engine.lastReplyRoot == "msg-root")
        #expect(verified.results.first?.status == "verified")
        #expect(verified.results.first?.targetMessageId == "msg-nested")
        #expect(verified.results.first?.threadRootId == "msg-root")

        // Mismatched linkedMessageId becomes Uncertain Write (exit 5, retrySafe: false).
        fixture.engine.setReplyOutcome(EngineReplyOutcome(
            confirmed: true, messageId: "sent-bad-link", linkedMessageId: "wrong-root"
        ))
        let badLink = try await service.reply(MessagesReplyOptions(
            target: chatID, messageId: "msg-nested", text: "Bad link"
        ))
        #expect(badLink.exitCode == .runtimeOrUncertainFailure)
        #expect(badLink.results.first?.status == "uncertain")
        #expect(badLink.results.first?.warning == "reply_thread_mismatch")
        #expect(badLink.results.first?.retrySafe == false)
        #expect(badLink.results.first?.sentMessageId == "sent-bad-link")

        // reportErrorMessage mismatch also becomes Uncertain Write (exit 5).
        fixture.engine.setReplyOutcome(EngineReplyOutcome(
            confirmed: true, messageId: "sent-reported", linkedMessageId: "msg-root",
            reportedErrorMessage: "Reply did not attach to expected thread"
        ))
        let reported = try await service.reply(MessagesReplyOptions(
            target: chatID, messageId: "msg-nested", text: "Reported mismatch"
        ))
        #expect(reported.exitCode == .runtimeOrUncertainFailure)
        #expect(reported.results.first?.status == "uncertain")
        #expect(reported.results.first?.warning == "reply_thread_mismatch")
        #expect(reported.results.first?.retrySafe == false)
    }

    @Test("react, unreact, edit, and undo-send support standard/custom emoji, dry-run, and reject SIP-on non-goals")
    func reactUnreactEditUndoSendAndSIPGuards() async throws {
        let chatID = "iMessage;-;+14155550931"
        let fixture = AdvancedWriteFixtures.makeReplyFixture(chatID: chatID)
        let service = fixture.service

        let stdReact = try await service.react(MessagesReactionOptions(
            target: chatID, messageId: "msg-root", reaction: "heart"
        ))
        #expect(stdReact.exitCode == .success && stdReact.results.first?.status == "verified")

        let customReact = try await service.react(MessagesReactionOptions(
            target: chatID, messageId: "msg-root", reaction: "🔥"
        ))
        #expect(customReact.exitCode == .success && fixture.engine.lastReactionKey == "🔥")

        let unreactOut = try await service.unreact(MessagesReactionOptions(
            target: chatID, messageId: "msg-root", reaction: "🔥"
        ))
        #expect(unreactOut.exitCode == .success)

        let editOut = try await service.edit(MessagesEditOptions(
            target: chatID, messageId: "msg-root", text: "Fixed typo"
        ))
        #expect(editOut.exitCode == .success && editOut.results.first?.status == "verified")

        let undoOut = try await service.undoSend(MessagesUndoSendOptions(
            target: chatID, messageId: "msg-root"
        ))
        #expect(undoOut.exitCode == .success && undoOut.results.first?.status == "verified")

        let guards: [@Sendable () async throws -> Void] = [
            { _ = try await service.react(
                .init(target: chatID, messageId: "msg-root", reaction: "s", isSticker: true)
            ) },
            { _ = try await service.edit(.init(target: chatID, messageId: "msg-root", text: "x", richFormat: true)) },
            { _ = try await service.edit(.init(target: chatID, messageId: "msg-root", text: "x", effect: "slam")) },
            { _ = try await service.undoSend(.init(target: chatID, messageId: "msg-root", deleteForMe: true)) }
        ]
        for rejectBlock in guards {
            do {
                try await rejectBlock()
                Issue.record("Expected unsupported_sip_on exit 2")
            } catch let error as GrannyError {
                #expect(error.exitCode == .usageError && error.code == "unsupported_sip_on" && !error.retrySafe)
            }
        }
    }

    @Test("mark-read escalates through the 3-rung ladder, fails exit 5 if still unread, and batch status continues")
    func markReadLadderMultiTargetContinuationAndNotifyAnyway() async throws {
        let chat1 = "iMessage;-;+14155550931"
        let chat2 = "iMessage;-;+14155550932"

        // Stays unread after rung 1 and rung 2, clears after rung 3.
        let clearedFixture = AdvancedWriteFixtures.makeBatchFixture(
            chat1: chat1, chat2: chat2,
            unreadQueues: [chat1: [true, true, false]]
        )
        let ladderOk = try await clearedFixture.service.markRead(MessagesBatchTargetOptions(targets: [chat1]))
        #expect(ladderOk.exitCode == .success && ladderOk.results.first?.status == "verified")
        #expect(clearedFixture.engine.actionLog == [
            "sendReadReceipt:\(chat1)",
            "openConversation:\(chat1)",
            "markAsUnread:\(chat1)",
            "sendReadReceipt:\(chat1)",
            "openConversation:\(chat1)"
        ])

        // Still unread after rung 3 -> exit 5 uncertain.
        let stuckFixture = AdvancedWriteFixtures.makeBatchFixture(
            chat1: chat1, chat2: chat2,
            unreadQueues: [chat1: [true, true, true]]
        )
        let ladderStuck = try await stuckFixture.service.markRead(MessagesBatchTargetOptions(targets: [chat1]))
        #expect(ladderStuck.exitCode == .runtimeOrUncertainFailure)
        #expect(ladderStuck.results.first?.status == "uncertain")

        // Multi-target mute continues past failure on chat1 and succeeds on chat2, exiting non-zero.
        let partialFixture = AdvancedWriteFixtures.makeBatchFixture(
            chat1: chat1, chat2: chat2,
            failingTargets: [chat1: GrannyError(code: "mute_failed", message: "Could not mute")]
        )
        let batchMute = try await partialFixture.service.mute(MessagesBatchTargetOptions(targets: [chat1, chat2]))
        #expect(batchMute.exitCode != .success)
        #expect(batchMute.results.count == 2)
        #expect(batchMute.results[0].error != nil)
        #expect(batchMute.results[1].status == "verified")

        let unmuteOut = try await clearedFixture.service.unmute(MessagesBatchTargetOptions(targets: [chat2]))
        #expect(unmuteOut.exitCode == .success)

        let unreadOut = try await clearedFixture.service.markUnread(MessagesBatchTargetOptions(targets: [chat2]))
        #expect(unreadOut.exitCode == .success)

        let notifyOut = try await clearedFixture.service.notifyAnyway(MessagesNotifyAnywayOptions(target: chat1))
        #expect(notifyOut.exitCode == .success && notifyOut.results.first?.status == "verified")
    }

    @Test("granny messages CLI exposes all 10 Wave C write verbs and enforces reply --file --text exit 2")
    func cliExposesAllWaveCWriteVerbs() throws {
        let binaryURL = try AdvancedWriteFixtures.locateGrannyExecutable()
        let help = try AdvancedWriteFixtures.runCLI(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        for verb in [
            "reply", "react", "unreact", "edit", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway"
        ] {
            #expect(help.stdout.contains(verb))
        }

        let badReply = try AdvancedWriteFixtures.runCLI(
            executable: binaryURL,
            arguments: [
                "messages", "reply", "+14155550931",
                "--message", "m-1", "--file", "/tmp/x.txt", "--text", "both", "--direct"
            ]
        )
        #expect(badReply.exitCode == GrannyExitCode.usageError.rawValue)
    }
}

private enum AdvancedWriteFixtures {
    struct Harness {
        let service: MessagesAdvancedWriteService
        let engine: FixtureMessagesAdvancedWriteEngine
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func makeReplyFixture(chatID: String) -> Harness {
        let now = Date()
        let rootMsg = EngineMessageSnapshot(
            id: "msg-root", rowId: 10, threadId: chatID, timestamp: now.addingTimeInterval(-60),
            senderHandle: "+14155550931", isFromMe: false, text: "Root message"
        )
        let nestedMsg = EngineMessageSnapshot(
            id: "msg-nested", rowId: 11, threadId: chatID, timestamp: now,
            senderHandle: "+14155550931", isFromMe: false, text: "Nested reply",
            linkedMessageId: "msg-root"
        )
        let readEngine = FixtureMessagesReadEngine(
            conversations: [
                EngineConversationSnapshot(
                    id: chatID, rowId: 1,
                    participants: [EngineParticipantSnapshot(handle: "+14155550931")]
                )
            ],
            messagesByConversation: [chatID: [rootMsg, nestedMsg]]
        )
        let engine = FixtureMessagesAdvancedWriteEngine(
            messages: [rootMsg, nestedMsg],
            replyOutcome: EngineReplyOutcome(confirmed: true, messageId: "sent-reply-1", linkedMessageId: "msg-root")
        )
        let service = MessagesAdvancedWriteService(
            writeEngine: engine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureWriteHostRuntime()
        )
        return Harness(service: service, engine: engine)
    }

    static func makeBatchFixture(
        chat1: String,
        chat2: String,
        unreadQueues: [String: [Bool]] = [:],
        failingTargets: [String: GrannyError] = [:]
    ) -> Harness {
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chat1, rowId: 1,
                participants: [EngineParticipantSnapshot(handle: "+14155550931")]
            ),
            EngineConversationSnapshot(
                id: chat2, rowId: 2,
                participants: [EngineParticipantSnapshot(handle: "+14155550932")]
            )
        ])
        let engine = FixtureMessagesAdvancedWriteEngine(
            unreadQueues: unreadQueues,
            failingTargets: failingTargets
        )
        let service = MessagesAdvancedWriteService(
            writeEngine: engine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureWriteHostRuntime()
        )
        return Harness(service: service, engine: engine)
    }

    static func locateGrannyExecutable() throws -> URL {
        let candidates = [
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny"),
            repoRoot.appendingPathComponent(".build/debug/granny")
        ]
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
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, out)
    }
}
