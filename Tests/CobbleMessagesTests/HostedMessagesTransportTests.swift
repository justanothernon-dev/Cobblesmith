import Darwin
import Foundation
@testable import SmithCore
import Testing

@Suite("Hosted Messages CLI transport")
struct HostedMessagesTransportTests {
    @Test("A missing or invalid live send receipt returns an inspection command for every item",
          arguments: [false, true])
    func disconnectedSend(invalidFrame: Bool) async throws {
        let home = URL(fileURLWithPath: "/tmp").appendingPathComponent("msg-\(UUID().uuidString.prefix(8))")
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        try FileManager.default.createDirectory(at: paths.socketURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let listener = try PermissionHostSocket()
        try listener.withAddress(paths.socketURL) { Darwin.bind(listener.descriptor, $0, $1) }
        try #require(listen(listener.descriptor, 1) == 0)

        let process = Process()
        process.executableURL = try MessagesTestCLI.executable()
        process.arguments = ["messages", "send", "fixture@example.invalid", "--text", "First", "--text", "Second"]
        let overrides = ["HOME": home.path, "COBBLE_MESSAGES_PRIMARY_INSTANCE": "1"]
        process.environment = ProcessInfo.processInfo.environment.merging(overrides) { _, value in value }
        process.currentDirectoryURL = home
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        var incoming = pollfd(fd: listener.descriptor, events: Int16(POLLIN), revents: 0)
        try #require(poll(&incoming, 1, 5000) == 1)
        let peer = try PermissionHostSocket(owning: accept(listener.descriptor, nil, nil))
        let request = try peer.receive(PermissionHostWireRequest.self)
        if invalidFrame { try peer.send(PermissionHostFrame.line("unexpected stream frame")) }
        peer.disconnect()
        #expect(request.kind == .oneShot && request.lane == .serializedWrite(domain: "messages"))
        #expect(request.arguments.contains("--primary-instance"))
        #expect(URL(fileURLWithPath: request.callerCwd).resolvingSymlinksInPath().path
                == home.resolvingSymlinksInPath().path)
        let deadline = ContinuousClock.now + .seconds(5)
        while process.isRunning && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!process.isRunning)
        #expect(process.terminationStatus == 5)
        let data = try #require(try output.fileHandleForReading.readToEnd())
        let envelope = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let receipts = try #require(envelope["results"] as? [[String: Any]])
        #expect(receipts.count == 2)
        for receipt in receipts {
            #expect(receipt["status"] as? String == "uncertain")
            #expect(receipt["retrySafe"] as? Bool == false)
            #expect(receipt["nextCommand"] as? String == "cobble messages thread 'fixture@example.invalid'")
        }
    }
}
