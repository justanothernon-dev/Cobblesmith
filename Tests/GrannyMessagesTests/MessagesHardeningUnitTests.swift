import Darwin
import Foundation
@testable import GrannyMessages
import Testing

@Suite("Messages delivery and host recovery")
struct MessagesHardeningUnitTests {
    private let chat = "any;-;alex@example.invalid"

    @Test(arguments: [nil, "root"] as [String?])
    func pendingReadbackSettles(link: String?) async throws {
        let expectation = SentMessageExpectation(conversation: chat, text: "Hello", file: nil, link: link)
        let result = try await expectation.readback(in: [
            .init(id: "sent", timestamp: 1, senderID: "self", text: "Hello",
                  sendStatus: .init(status: .pending, reason: "", ts: 1), linkedMessageID: link,
                  threadID: "SMS;-;Alex@example.invalid")
        ], runtime: FixtureWriteHostRuntime()) { id in
            #expect(id == "sent")
            return .init(id: id, timestamp: 1, senderID: "self", text: "Hello", linkedMessageID: link,
                         threadID: "iMessage;-;alex@example.invalid")
        }
        #expect(result.message?.id == "sent")
        #expect(result.mismatch == nil)
    }

    @Test func specificMismatch() async throws {
        for reason in ["pending", "conversation", "text", "attachment", "reply link"] {
            let expectation = SentMessageExpectation(conversation: chat, text: reason == "text" ? "Other" : nil,
                                                     file: reason == "attachment" ? "/tmp/report.txt" : nil,
                                                     link: reason == "reply link" ? "root" : nil)
            let result = try await expectation.readback(in: [
                .init(id: "sent", timestamp: 1, senderID: "self", text: "Hello",
                      sendStatus: .init(status: .pending, reason: "", ts: 1),
                      threadID: reason == "conversation" ? "SMS;+;alex@example.invalid" : chat)
            ], runtime: FixtureWriteHostRuntime()) { _ in
                #expect(reason == "pending")
                return nil
            }
            #expect(result.mismatch?.contains(reason) == true)
        }
    }

    @Test func groupAndDirectAliases() {
        #expect(SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat123"))
        #expect(SentMessageExpectation.sameConversation("SMS;-;4155550199", "iMessage;-;+14155550199"))
        #expect(!SentMessageExpectation.sameConversation("SMS;+;chat123", "any;+;chat321"))
        #expect(!SentMessageExpectation.sameConversation("RCS;-;chat123", "any;-;chat123"))
    }

    @Test func parkedWindowHint() throws {
        let receipt = WriteReceiptItem(status: "uncertain", hint: "Timed out verifying parked Messages AX main window")
        let hint = try #require(receipt.hint)
        #expect(hint.contains("full-screen Spaces"))
        #expect(hint.contains("granny messages stop-host --restart-messages"))
        #expect(hint.contains("--primary-instance"))
    }

    private func temporaryHome() throws -> URL {
        let home = URL(fileURLWithPath: "/tmp/gwh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @Test func recoveryChecksEveryRecordedIdentity() throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = WriteHostPaths(socketURL: home.appendingPathComponent("socket"),
                                   stateURL: home.appendingPathComponent("state"))
        let recorded = (101...104).map {
            WriteHostProcessIdentity(pid: $0, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: true)
        }
        let runtime = FixtureWriteHostRuntime(processes: [
            recorded[0], recorded[1],
            .init(pid: 103, startTimeEpochSeconds: 10.1, isSecondaryMessagesInstance: true),
            .init(pid: 104, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: false),
            .init(pid: 105, startTimeEpochSeconds: 10, isSecondaryMessagesInstance: true)
        ])
        try paths.record(secondaries: recorded, at: Date())
        try paths.recoverState(runtime: runtime)
        #expect(runtime.terminatedPIDs == [101, 102])
        #expect(try paths.readState()?.ownedProcesses.isEmpty == true)
    }

    @Test func stopDisposesWhileHandlerStillIgnoresCancellation() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = WriteHostPaths(socketURL: home.appendingPathComponent("socket"),
                                   stateURL: home.appendingPathComponent("state"))
        let started = AsyncStream<Void>.makeStream()
        let server = MessagesWriteHostServer(
            paths: paths, runtime: FixtureWriteHostRuntime(), stopDrainMilliseconds: 50, onDispose: {},
            handler: { _ in
                started.continuation.finish()
                // An SDK call that ignores the handler's cancellation still owns this task for one second.
                _ = await Task { try? await Task.sleep(for: .seconds(1)) }.value
                return .init(exitCode: 0, stdout: Task.isCancelled ? "cancelled" : "completed")
            }
        )
        try server.start()
        let client = MessagesWriteHostClient(paths: paths)
        async let write = client.sendAsync(.init(action: "mark-read"))
        for await _ in started.stream {}
        let begin = ContinuousClock.now
        let result = try await client.stopHostAsync()
        #expect(ContinuousClock.now - begin < .milliseconds(800))
        #expect(result.wasRunning)
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
        #expect(try await write.stdout == "cancelled")
    }

    @Test func forceStopsSuspendedHostAndRemovesFiles() async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = WriteHostPaths.default(environment: ["HOME": home.path])
        let host = Process()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        host.executableURL = root.appendingPathComponent(".build/debug/granny")
        host.arguments = ["messages", "serve-write-host", "--direct"]
        host.environment = ProcessInfo.processInfo.environment.merging(["HOME": home.path]) { _, new in new }
        try host.run()
        defer { if host.isRunning { kill(host.processIdentifier, SIGKILL) } }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: paths.stateURL.path), host.isRunning,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(try paths.readState()?.hostPid == host.processIdentifier)
        try #require(kill(host.processIdentifier, SIGSTOP) == 0)
        let result = try await MessagesWriteHostClient(paths: paths).stopHostAsync(force: true)
        #expect(result.wasRunning)
        host.waitUntilExit()
        #expect(host.terminationStatus == SIGKILL)
        #expect(!FileManager.default.fileExists(atPath: paths.socketURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test(arguments: [true, false], [true, false])
    func restartOnlyWhenRequested(force: Bool, restart: Bool) async throws {
        let home = try temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let client = MessagesWriteHostClient(paths: .default(environment: ["HOME": home.path]))
        var restarted = false
        let result = try await client.stopHostAsync(force: force, restartMessages: restart) { restarted = true }
        #expect(result.stopped && !result.wasRunning)
        #expect(restarted == restart)
    }
}
