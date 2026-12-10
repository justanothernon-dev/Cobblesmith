import Foundation
import SmithCore
import SmithIdentity
import CobbleMessages
import SmithTestSupport
import Testing

@Suite("Messages Send and New Acceptance")
struct MessagesWriteHostAcceptanceTests {
    @Test("send separates file before text, stops on uncertain, and honors screen_locked, dry-run, and expect-latest")
    func sendOrderingDryRunFreshnessGuardScreenLockAndCleanup() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-send-\(UUID().uuidString).txt")
        try Data("hello attachment".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let chatID = "iMessage;-;+14155550911"
        let fixture = WriteTestHelpers.makeSendFixture(chatID: chatID)
        let (service, writeEngine, screen) = (fixture.service, fixture.writeEngine, fixture.screen)

        do {
            _ = try await service.send(MessagesSendOptions(target: chatID, texts: ["Hi"]))
            Issue.record("Expected screen_locked error")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "screen_locked")
            #expect(error.retrySafe == true)
            #expect(writeEngine.sendCalls.isEmpty)
        }

        screen.locked = false
        let dryOut = try await service.send(
            MessagesSendOptions(target: chatID, texts: ["Caption"], filePath: tempFile.path, dryRun: true)
        )
        #expect(dryOut.resolvedExitCode == .success && dryOut.outcome.dryRun == true)
        #expect(dryOut.results.count == 2 && dryOut.results[0].hint != nil)
        #expect(writeEngine.sendCalls.isEmpty)

        do {
            _ = try await service.send(MessagesSendOptions(target: chatID, texts: ["Hi"], expectLatest: "m-old"))
            Issue.record("Expected new_messages_arrived error")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "new_messages_arrived")
            #expect(error.retrySafe == true && error.newMessages?.count == 1)
        }

        let batchOut = try await service.send(
            MessagesSendOptions(target: chatID, texts: ["First text", "Second text"], filePath: tempFile.path)
        )
        #expect(batchOut.resolvedExitCode == .runtimeOrUncertainFailure)
        #expect(writeEngine.sendCalls.count == 2)
        #expect(writeEngine.sendCalls[0].filePath == tempFile.path && writeEngine.sendCalls[0].text == nil)
        #expect(writeEngine.sendCalls[1].text == "First text" && writeEngine.sendCalls[1].filePath == nil)
        #expect(batchOut.results.map(\.status) == ["verified", "uncertain", "not_sent"])
        #expect(batchOut.results[0].markedRead == false && batchOut.results[0].warning != nil)
        #expect(batchOut.results[1].retrySafe == false && batchOut.results[1].nextCommand != nil)
    }

    @Test("new resolves Contacts without prior chat, rejects multi-handle exit 10 and --title exit 2, and polls groups")
    func newConversationResolutionSipRejectionAndGroupSettlePoll() async throws {
        let contacts = [
            ContactCard(id: "c-one", displayName: "Taylor One", phoneHandles: ["+14155550921"]),
            ContactCard(id: "c-two", displayName: "Quinn Two", phoneHandles: ["+14155550922"]),
            ContactCard(id: "c-multi", displayName: "Morgan Multi", phoneHandles: ["+14155550923", "+14155550924"])
        ]
        let writeEngine = FixtureMessagesWriteEngine(
            createThreadOutcome: .acceptedWithoutId,
            matchingSnapshotsQueue: [
                [],
                [ParticipantConversationSnapshot(conversationId: "iMessage;+;chat-group-1", latestMessageId: "m-grp-1")]
            ]
        )
        let service = MessagesWriteService(
            writeEngine: writeEngine,
            readEngine: FixtureMessagesReadEngine(),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted, cards: contacts)),
            isScreenLocked: { false }
        )

        do {
            _ = try await service.createConversation(
                MessagesNewOptions(recipients: ["Taylor One", "Quinn Two"], text: "Hello", title: "No Title")
            )
            Issue.record("Expected unsupported_sip_on error for --title")
        } catch let error as SmithError {
            #expect(error.exitCode == .usageError && error.code == "unsupported_sip_on" && !error.retrySafe)
        }

        do {
            _ = try await service.createConversation(MessagesNewOptions(recipients: ["Morgan Multi"], text: "Hi"))
            Issue.record("Expected exit 10 for multi-handle Contact Card")
        } catch let error as SmithError {
            #expect(error.exitCode == .ambiguousTarget && (error.candidates?.count ?? 0) >= 2)
        }

        let created = try await service.createConversation(
            MessagesNewOptions(recipients: ["Taylor One", "Quinn Two"], text: "Kickoff")
        )
        #expect(created.resolvedExitCode == .success && created.results.first?.status == "verified")
        #expect(created.results.first?.conversationId == "iMessage;+;chat-group-1")
        #expect(created.results.first?.created == true && created.results.first?.sentMessageId == "m-grp-1")
    }

    @Test("cobble CLI exposes messages send/new, root stop-host, and rejects new --title with exit 2")
    func cliExposesSendNewStopHostAndRejectsTitle() async throws {
        let binaryURL = try TestCLI.executable()
        let help = try await TestProcess.run(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("send"))
        #expect(help.stdout.contains("new"))

        let rootHelp = try await TestProcess.run(executable: binaryURL, arguments: ["--help"])
        #expect(rootHelp.exitCode == 0)
        #expect(rootHelp.stdout.contains("stop-host"))

        let titleReject = try await TestProcess.run(
            executable: binaryURL,
            arguments: ["messages", "new", "--to", "+14155550921", "--text", "Hi", "--title", "Forbidden", "--direct"]
        )
        #expect(titleReject.exitCode == SmithExitCode.usageError.rawValue)
        #expect(titleReject.stdout.contains("unsupported_sip_on"))
    }
}

private enum WriteTestHelpers {

    struct SendFixture {
        let service: MessagesWriteService
        let writeEngine: FixtureMessagesWriteEngine
        let screen: ScreenLockSwitch
    }

    final class ScreenLockSwitch: @unchecked Sendable {
        private let lock = NSLock()
        private var value = true
        var locked: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    static func makeSendFixture(chatID: String) -> SendFixture {
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1,
                participants: [EngineParticipantSnapshot(handle: "+14155550911")]
            )
        ])
        let screen = ScreenLockSwitch()
        let unseen = SmithErrorMessagePreview(
            id: "m-new", timestamp: "2026-11-29T12:00:00Z", sender: "+14155550911", text: "Wait"
        )
        let writeEngine = FixtureMessagesWriteEngine(
            sendOutcomes: [
                .verified(messageId: "m-file"),
                .uncertain(messageId: nil, warning: "readback_timeout", detail: "Timed out")
            ],
            unreadByConversation: [chatID: true],
            readReceiptError: SmithError(code: "cleanup_failed", message: "Could not clear"),
            unseenByConversation: [chatID: [unseen]]
        )
        let service = MessagesWriteService(
            writeEngine: writeEngine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            isScreenLocked: { screen.locked }
        )
        return SendFixture(service: service, writeEngine: writeEngine, screen: screen)
    }
}
