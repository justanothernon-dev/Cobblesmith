import Darwin
import Foundation
@testable import SmithCore
import Testing

@Suite("PermissionHost Unit Tests")
struct PermissionHostUnitTests {
    @Test("Context detects the Permission Host from bundle, executable path, or environment")
    func contextDetectsPermissionHost() {
        let home = URL(fileURLWithPath: "/tmp/cobble-unit-home", isDirectory: true)
        let plainBundle = URL(fileURLWithPath: "/tmp/cobble-unit/bin", isDirectory: true)
        func inside(_ environment: [String: String], _ arguments: [String], _ bundle: URL) -> Bool {
            PermissionHostContext.current(
                environment: environment,
                arguments: arguments,
                bundleURL: bundle,
                homeDirectoryURL: home
            ).isRunningInsidePermissionHost
        }

        #expect(!inside([:], ["/tmp/cobble-unit/bin/cobble", "doctor"], plainBundle))
        #expect(inside([:], ["cobble"], URL(fileURLWithPath: "/tmp/cobble-unit/Cobblesmith.app", isDirectory: true)))
        #expect(inside([:], ["/tmp/cobble-unit/Cobblesmith.app/Contents/MacOS/cobble"], plainBundle))
        #expect(inside(["COBBLE_IN_PERMISSION_HOST": "1"], ["cobble"], plainBundle))
        #expect(!inside(["COBBLE_IN_PERMISSION_HOST": "0"], ["cobble"], plainBundle))
    }

    @Test("Context resolves the installed bundle from COBBLE_APP_BUNDLE, then the home Applications folder")
    func contextResolvesInstalledBundle() throws {
        let home = try Fixture.makeTempRoot("home")
        defer { try? FileManager.default.removeItem(at: home) }
        let homeApp = home.appendingPathComponent("Applications/Cobblesmith.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Cobblesmith.app", isDirectory: true)
        func resolved(_ environment: [String: String]) -> String? {
            PermissionHostContext.current(
                environment: environment,
                arguments: ["cobble"],
                bundleURL: home,
                homeDirectoryURL: home
            ).installedAppBundleURL?.standardizedFileURL.path
        }

        #expect(resolved(["COBBLE_APP_BUNDLE": "/tmp/cobble-unit/Custom.app"]) == "/tmp/cobble-unit/Custom.app")

        if !FileManager.default.fileExists(atPath: systemApp.path) {
            #expect(resolved([:]) == homeApp.standardizedFileURL.path)
        }

        try FileManager.default.createDirectory(at: homeApp, withIntermediateDirectories: true)
        #expect(resolved([:]) == homeApp.standardizedFileURL.path)
    }

    @Test("Concurrent cold callers serialize host spawning so spawner runs once, and cross-commit stop succeeds")
    func concurrentColdCallersSpawnOnceAndCrossCommitStopSucceeds() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "once")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let box = ServerBox()
        let spawner: PermissionHostClient.Spawner = { spawnPaths in
            box.recordSpawn {
                let server = PermissionHostServer(paths: spawnPaths, buildCommit: "v1") { _, _ in
                    .init(exitCode: 0, stdout: Data("ok".utf8))
                }
                try server.start()
                return server
            }
        }
        let clientA = PermissionHostClient(paths: paths, buildCommit: "v1", spawner: spawner)
        let clientB = PermissionHostClient(paths: paths, buildCommit: "v1", spawner: spawner)
        async let resA = clientA.sendOneShot(HostTestFixture.readRequest(commit: "v1", cwd: dir.path))
        async let resB = clientB.sendOneShot(HostTestFixture.readRequest(commit: "v1", cwd: dir.path))
        let (outA, outB) = try await (resA, resB)
        #expect(outA.exitCode == 0 && outB.exitCode == 0)
        #expect(box.spawnCount == 1)

        // A newer commit CLI calling stop-host still stops an older host cleanly via mismatch -> targeted stop.
        let newerClient = PermissionHostClient(paths: paths, buildCommit: "v2")
        let stopped = try await newerClient.stopHostAsync()
        #expect(stopped.stopped && stopped.wasRunning)
        await box.clear()
    }

    @Test("PermissionHostWireRequest.Lane encodes concurrent and domain serializedWrite and rejects bare string")
    func laneWireCompatibility() throws {
        let encodedConcurrent = try JSONEncoder().encode(PermissionHostWireRequest.Lane.concurrent)
        #expect(String(data: encodedConcurrent, encoding: .utf8) == "\"concurrent\"")
        let decodedConcurrent = try JSONDecoder().decode(
            PermissionHostWireRequest.Lane.self, from: Data("\"concurrent\"".utf8)
        )
        #expect(decodedConcurrent == .concurrent)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                PermissionHostWireRequest.Lane.self,
                from: Data("\"serializedWrite\"".utf8)
            )
        }
        let domainLane = PermissionHostWireRequest.Lane.serializedWrite(domain: "calendar")
        let roundTrip = try JSONDecoder().decode(
            PermissionHostWireRequest.Lane.self,
            from: JSONEncoder().encode(domainLane)
        )
        #expect(roundTrip == domainLane)
    }

    @Test("PermissionHostSocket rejects frames over 32 MiB with EMSGSIZE and reports peerEffectiveUID")
    func socketEnforcesMaxFrameBytesAndPeerEffectiveUID() throws {
        var pair: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let reader = try PermissionHostSocket(owning: pair[0])
        let writer = try PermissionHostSocket(owning: pair[1])
        #expect(reader.peerEffectiveUID == geteuid())
        #expect(PermissionHostSocket.maxFrameBytes == 32 * 1024 * 1024)

        var oversized = UInt32(PermissionHostSocket.maxFrameBytes + 1).bigEndian
        let written = withUnsafeBytes(of: &oversized) { buffer in
            Darwin.write(writer.descriptor, buffer.baseAddress, buffer.count)
        }
        #expect(written == MemoryLayout<UInt32>.size)

        do {
            _ = try reader.receive(PermissionHostWireRequest.self)
            Issue.record("Expected EMSGSIZE for frame exceeding 32 MiB")
        } catch let error as POSIXError {
            #expect(error.code == .EMSGSIZE)
        }
    }

    @Test("PermissionHostServer returns typed permission_host_frame_too_large on oversized reply")
    func serverReturnsTypedFrameTooLargeOnOversizedReply() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "oversize")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let deliveryFailed = FlagBox()
        let server = PermissionHostServer(paths: paths, buildCommit: "v1") { _, _ in
            // Raw stdout is base64-encoded inside the JSON wire frame, so 25 MiB raw exceeds 32 MiB on the wire.
            PermissionHostWireResponse(
                exitCode: 0,
                stdout: Data(repeating: 0x41, count: 25 * 1024 * 1024),
                onDeliveryFailure: { deliveryFailed.set() }
            )
        }
        try server.start()
        defer { Task { await server.stop() } }

        let client = PermissionHostClient(paths: paths, buildCommit: "v1")
        let error = await #expect(throws: SmithError.self) {
            _ = try await client.sendOneShot(HostTestFixture.readRequest(commit: "v1", cwd: dir.path))
        }
        #expect(error?.code == "permission_host_frame_too_large")
        #expect(error?.retrySafe == false)
        #expect(deliveryFailed.value)
        await server.stop()
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

private final class ServerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var server: PermissionHostServer?
    private var spawns = 0

    var spawnCount: Int { lock.withLock { spawns } }

    func recordSpawn(_ start: () throws -> PermissionHostServer) {
        let created = try? start()
        lock.withLock {
            spawns += 1
            if let created { server = created }
        }
    }

    func clear() async {
        let active = lock.withLock { () -> PermissionHostServer? in
            defer { server = nil }
            return server
        }
        await active?.stop()
    }
}

private enum Fixture {
    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-unit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
