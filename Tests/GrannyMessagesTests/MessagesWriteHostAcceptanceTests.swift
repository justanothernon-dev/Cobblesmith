import Foundation
import GrannyCore
import GrannyMessages
import Testing

@Suite("Messages Warm Write Host, Send, and New Acceptance")
struct MessagesWriteHostAcceptanceTests {
    @Test("Real AF_UNIX host serializes writes, enforces write_busy, cleans stale secondary PID, and stops cleanly")
    func unixSocketSerializationBusyStopHostAndStaleSecondaryPIDCleanup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-wh-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = WriteHostPaths(
            socketURL: tempDir.appendingPathComponent("host.sock"),
            stateURL: tempDir.appendingPathComponent("host.json")
        )
        let primary = WriteHostProcessIdentity(
            pid: 4001, startTimeEpochSeconds: 1000, isSecondaryMessagesInstance: false
        )
        let stale = WriteHostProcessIdentity(pid: 4002, startTimeEpochSeconds: 1050, isSecondaryMessagesInstance: true)
        let other = WriteHostProcessIdentity(pid: 4003, startTimeEpochSeconds: 9999, isSecondaryMessagesInstance: true)
        let runtime = FixtureWriteHostRuntime(processes: [primary, stale, other])

        let priorState = WriteHostStateRecord(
            hostPid: 99999, secondaryMessages: stale, updatedAt: "2026-11-29T00:00:00Z"
        )
        try JSONEncoder().encode(priorState).write(to: paths.stateURL)

        let disposeCounter = WriteCounter()
        let server = MessagesWriteHostServer(
            paths: paths, runtime: runtime, idleTimeoutSeconds: 60, busyWaitMilliseconds: 80,
            onDispose: { disposeCounter.increment() },
            handler: { req in
                if req.action == "slow" { try? await Task.sleep(for: .milliseconds(250)) }
                return WriteHostWireResponse(exitCode: 0, stdout: "{\"ok\":true}\n")
            }
        )
        try server.start()
        #expect(runtime.terminatedPIDs == [4002])

        let client = MessagesWriteHostClient(paths: paths)
        async let firstCall: WriteHostWireResponse = client.sendAsync(WriteHostWireRequest(action: "slow"))
        try await Task.sleep(for: .milliseconds(25))
        do {
            _ = try await client.sendAsync(WriteHostWireRequest(action: "second"))
            Issue.record("Expected write_busy pre-dispatch error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "write_busy")
            #expect(error.retrySafe == true)
        }
        #expect((try await firstCall).exitCode == 0)

        let stopRes = try await client.stopHostAsync()
        #expect(stopRes.stopped == true)
        #expect(stopRes.wasRunning == true)
        #expect(disposeCounter.count == 1)
    }

    @Test("send separates file before text, stops on uncertain, and honors screen_locked, dry-run, and expect-latest")
    func sendOrderingDryRunFreshnessGuardScreenLockAndCleanup() async throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-send-\(UUID().uuidString).txt")
        try Data("hello attachment".utf8).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let chatID = "iMessage;-;+14155550911"
        let fixture = WriteTestHelpers.makeSendFixture(chatID: chatID)
        let (service, writeEngine, runtime) = (fixture.service, fixture.writeEngine, fixture.runtime)

        do {
            _ = try await service.send(MessagesSendOptions(target: chatID, texts: ["Hi"]))
            Issue.record("Expected screen_locked error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "screen_locked")
            #expect(error.retrySafe == true)
            #expect(writeEngine.sendCalls.isEmpty)
        }

        runtime.screenLocked = false
        let dryOut = try await service.send(
            MessagesSendOptions(target: chatID, texts: ["Caption"], filePath: tempFile.path, dryRun: true)
        )
        #expect(dryOut.exitCode == .success && dryOut.meta.dryRun == true)
        #expect(dryOut.results.count == 2 && dryOut.results[0].hint != nil)
        #expect(writeEngine.sendCalls.isEmpty)

        do {
            _ = try await service.send(MessagesSendOptions(target: chatID, texts: ["Hi"], expectLatest: "m-old"))
            Issue.record("Expected new_messages_arrived error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.code == "new_messages_arrived")
            #expect(error.retrySafe == true && error.newMessages?.count == 1)
        }

        let batchOut = try await service.send(
            MessagesSendOptions(target: chatID, texts: ["First text", "Second text"], filePath: tempFile.path)
        )
        #expect(batchOut.exitCode == .runtimeOrUncertainFailure)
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
            runtime: FixtureWriteHostRuntime()
        )

        do {
            _ = try await service.createConversation(
                MessagesNewOptions(recipients: ["Taylor One", "Quinn Two"], text: "Hello", title: "No Title")
            )
            Issue.record("Expected unsupported_sip_on error for --title")
        } catch let error as GrannyError {
            #expect(error.exitCode == .usageError && error.code == "unsupported_sip_on" && !error.retrySafe)
        }

        do {
            _ = try await service.createConversation(MessagesNewOptions(recipients: ["Morgan Multi"], text: "Hi"))
            Issue.record("Expected exit 10 for multi-handle Contact Card")
        } catch let error as GrannyError {
            #expect(error.exitCode == .ambiguousTarget && (error.candidates?.count ?? 0) >= 2)
        }

        let created = try await service.createConversation(
            MessagesNewOptions(recipients: ["Taylor One", "Quinn Two"], text: "Kickoff")
        )
        #expect(created.exitCode == .success && created.results.first?.status == "verified")
        #expect(created.results.first?.conversationId == "iMessage;+;chat-group-1")
        #expect(created.results.first?.created == true && created.results.first?.sentMessageId == "m-grp-1")
    }

    @Test("granny messages CLI exposes send, new, stop-host and rejects new --title with exit 2")
    func cliExposesSendNewStopHostAndRejectsTitle() throws {
        let binaryURL = try WriteTestHelpers.locateGrannyExecutable()
        let help = try WriteTestHelpers.runCLI(executable: binaryURL, arguments: ["messages", "--help"])
        #expect(help.exitCode == 0)
        #expect(help.stdout.contains("send"))
        #expect(help.stdout.contains("new"))
        #expect(help.stdout.contains("stop-host"))

        let titleReject = try WriteTestHelpers.runCLI(
            executable: binaryURL,
            arguments: ["messages", "new", "--to", "+14155550921", "--text", "Hi", "--title", "Forbidden", "--direct"]
        )
        #expect(titleReject.exitCode == GrannyExitCode.usageError.rawValue)
        #expect(titleReject.stdout.contains("unsupported_sip_on"))
    }

    @Test("serve-write-host CLI process stays alive under async main until stop-host is sent")
    func serveWriteHostCLIStaysAliveUntilStopHost() async throws {
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gwh-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let stateDir = tempHome.appendingPathComponent(".local/state/granny", isDirectory: true)
        let paths = WriteHostPaths(
            socketURL: stateDir.appendingPathComponent("messages-write-host.sock", isDirectory: false),
            stateURL: stateDir.appendingPathComponent("messages-write-host.json", isDirectory: false)
        )
        let binaryURL = try WriteTestHelpers.locateGrannyExecutable()

        let host = Process()
        host.executableURL = binaryURL
        host.arguments = ["messages", "serve-write-host", "--direct"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        host.environment = env
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        defer {
            if host.isRunning { host.terminate() }
        }

        let client = MessagesWriteHostClient(paths: paths)
        let deadline = ContinuousClock.now + .seconds(15)
        var listening = false
        while ContinuousClock.now < deadline {
            if (try? client.isListening()) == true {
                listening = true
                break
            }
            if !host.isRunning { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(listening, "serve-write-host exited before becoming ready (running=\(host.isRunning))")

        // Stay alive across a brief idle window instead of exiting immediately after binding.
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.isRunning, "serve-write-host exited prematurely while idle")

        let stopResult = try await client.stopHostAsync()
        #expect(stopResult.stopped == true)
        #expect(stopResult.wasRunning == true)

        let exitDeadline = ContinuousClock.now + .seconds(5)
        while host.isRunning && ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!host.isRunning)
        #expect(host.terminationStatus == 0)
    }
}

private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

private enum WriteTestHelpers {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    struct SendFixture {
        let service: MessagesWriteService
        let writeEngine: FixtureMessagesWriteEngine
        let runtime: FixtureWriteHostRuntime
    }

    static func makeSendFixture(chatID: String) -> SendFixture {
        let readEngine = FixtureMessagesReadEngine(conversations: [
            EngineConversationSnapshot(
                id: chatID, rowId: 1,
                participants: [EngineParticipantSnapshot(handle: "+14155550911")]
            )
        ])
        let runtime = FixtureWriteHostRuntime(screenLocked: true)
        let unseen = GrannyErrorMessagePreview(
            id: "m-new", timestamp: "2026-11-29T12:00:00Z", sender: "+14155550911", text: "Wait"
        )
        let writeEngine = FixtureMessagesWriteEngine(
            sendOutcomes: [
                .verified(messageId: "m-file"),
                .uncertain(messageId: nil, warning: "readback_timeout", detail: "Timed out")
            ],
            unreadByConversation: [chatID: true],
            readReceiptError: GrannyError(code: "cleanup_failed", message: "Could not clear"),
            unseenByConversation: [chatID: [unseen]]
        )
        let service = MessagesWriteService(
            writeEngine: writeEngine,
            readEngine: readEngine,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: runtime
        )
        return SendFixture(service: service, writeEngine: writeEngine, runtime: runtime)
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
