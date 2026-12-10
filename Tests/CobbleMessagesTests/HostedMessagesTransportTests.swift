import SmithTestSupport
import Darwin
import Foundation
@testable import SmithCore
import Testing

@Suite("Hosted Messages CLI transport")
struct HostedMessagesTransportTests {
    @Test("A missing or invalid live send receipt returns an inspection command for every item",
          arguments: [false, true])
    func disconnectedSend(invalidFrame: Bool) async throws {
        let arguments = ["messages", "send", "fixture@example.invalid", "--text", "First", "--text", "Second"]
        let receipts = try await Self.disconnectedReceipts(arguments, invalidFrame: invalidFrame)
        #expect(receipts.count == 2)
        for receipt in receipts {
            #expect(receipt["status"] as? String == "uncertain")
            #expect(receipt["retrySafe"] as? Bool == false)
            #expect(receipt["nextCommand"] as? String == "cobble messages thread 'fixture@example.invalid'")
        }
    }

    @Test("S-14: a lost load-attachment receipt is uncertain and omits downloaded")
    func disconnectedLoadAttachment() async throws {
        let arguments = ["messages", "load-attachment", "fixture@example.invalid", "--message", "m-1"]
        let receipts = try await Self.disconnectedReceipts(arguments, invalidFrame: false)
        let receipt = try #require(receipts.first)
        #expect(receipts.count == 1 && receipt["status"] as? String == "uncertain")
        #expect(receipt["retrySafe"] as? Bool == false && receipt["targetMessageId"] as? String == "m-1")
        #expect(receipt["downloaded"] == nil && receipt["attachments"] == nil)
    }

    /// Runs one hosted write against a socket that accepts the request and then drops it.
    private static func disconnectedReceipts(_ arguments: [String], invalidFrame: Bool) async throws
        -> [[String: Any]] {
        let home = URL(fileURLWithPath: "/tmp").appendingPathComponent("msg-\(UUID().uuidString.prefix(8))")
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        try FileManager.default.createDirectory(at: paths.socketURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let listener = try PermissionHostSocket()
        try listener.withAddress(paths.socketURL) { Darwin.bind(listener.descriptor, $0, $1) }
        try #require(listen(listener.descriptor, 1) == 0)

        let binary = try TestCLI.executable()
        let overrides = ["HOME": home.path]
        let env = ProcessInfo.processInfo.environment.merging(overrides) { _, value in value }
        let (request, result) = try await TestProcess.withSlot { () async throws
            -> (PermissionHostWireRequest, TestProcessOutput) in
            let output = Task.detached {
                try TestProcess.runSync(executable: binary, arguments: arguments, environment: env,
                                        workingDirectory: home, timeout: .seconds(10))
            }
            var incoming = pollfd(fd: listener.descriptor, events: Int16(POLLIN), revents: 0)
            try #require(poll(&incoming, 1, 5000) == 1)
            let peer = try PermissionHostSocket(owning: accept(listener.descriptor, nil, nil))
            peer.setTimeouts(sendMilliseconds: 5000, receiveMilliseconds: 5000)
            let request = try peer.receive(PermissionHostWireRequest.self)
            if invalidFrame { try peer.send(PermissionHostFrame.line("unexpected stream frame")) }
            peer.disconnect()
            return (request, try await output.value)
        }
        #expect(request.kind == .oneShot && request.lane == .serializedWrite(domain: "messages"))
        #expect(request.arguments == arguments)
        #expect(URL(fileURLWithPath: request.callerCwd).resolvingSymlinksInPath().path
                == home.resolvingSymlinksInPath().path)
        #expect(result.exitCode == 5)
        let data = Data(result.stdout.utf8)
        let envelope = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(envelope["results"] as? [[String: Any]])
    }
}
