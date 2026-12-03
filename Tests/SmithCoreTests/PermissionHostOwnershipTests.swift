import Darwin
import Foundation
import SmithCore
import Testing

@Suite("Permission Host directory ownership")
struct PermissionHostOwnershipTests {
    @Test("An existing directory flock excludes startup and the host keeps that flock until shutdown")
    func exclusiveDirectoryLock() async throws {
        let home = try HostTestFixture.makeShortDir(prefix: "lock")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = HostTestFixture.paths(in: home)
        let directory = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(directory >= 0)
        defer { close(directory) }
        try #require(flock(directory, LOCK_EX | LOCK_NB) == 0)

        let server = PermissionHostServer(paths: paths) { _, _ in .init(exitCode: 0) }
        #expect(throws: POSIXError.self) { try server.start() }
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
        try #require(flock(directory, LOCK_UN) == 0)
        try server.start()
        #expect(flock(directory, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK)
        await server.stop()
        #expect(flock(directory, LOCK_EX | LOCK_NB) == 0)
    }

    @Test("A forged state record cannot force-stop another Cobblesmith host")
    func verifiedForceStop() async throws {
        let binary = try HostTestFixture.cobbleExecutable()
        let first = try HostTestFixture.makeShortDir(prefix: "force-a")
        defer { try? FileManager.default.removeItem(at: first) }
        let other = try HostTestFixture.makeShortDir(prefix: "force-b")
        defer { try? FileManager.default.removeItem(at: other) }
        let host = try launch(binary, home: first)
        defer { if host.isRunning { host.terminate() } }
        let unrelated = try launch(binary, home: other)
        defer { if unrelated.isRunning { unrelated.terminate() } }
        let paths = PermissionHostPaths.default(environment: ["HOME": first.path])
        let otherPaths = PermissionHostPaths.default(environment: ["HOME": other.path])
        try #require(try await HostTestFixture.waitUntil(timeout: .seconds(5)) {
            FileManager.default.fileExists(atPath: paths.stateURL.path)
                && FileManager.default.fileExists(atPath: otherPaths.stateURL.path)
        })
        let state = try Data(contentsOf: paths.stateURL)
        try Data(contentsOf: otherPaths.stateURL).write(to: paths.stateURL, options: .atomic)
        let client = PermissionHostClient(paths: paths)
        let refusal = await #expect(throws: SmithError.self) { try await client.stopHostAsync(force: true) }
        #expect(refusal?.exitCode == .permissionOrGuardBlocked && refusal?.retrySafe == true)
        #expect(host.isRunning && unrelated.isRunning)

        try state.write(to: paths.stateURL, options: .atomic)
        #expect(try await client.stopHostAsync(force: true).wasRunning)
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(2)) { !host.isRunning })
        #expect(host.terminationStatus == 0 && unrelated.isRunning)
        _ = try await PermissionHostClient(paths: otherPaths).stopHostAsync()
    }

    @Test("A slow cleanup hook keeps the directory lock and returns a bounded busy response")
    func boundedCleanup() async throws {
        let home = try HostTestFixture.makeShortDir(prefix: "cleanup")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = HostTestFixture.paths(in: home)
        let releaseDispose = AsyncStream<Void>.makeStream()
        let server = PermissionHostServer(paths: paths, stopDrainMilliseconds: 50, onDispose: {
            for await _ in releaseDispose.stream {}
        }, oneShotHandler: { _, _ in .init(exitCode: 0) })
        try server.start()
        let client = PermissionHostClient(paths: paths)
        let failure = await #expect(throws: SmithError.self) { try await client.stopHostAsync() }
        #expect(failure?.exitCode == .permissionOrGuardBlocked && failure?.retrySafe == true)
        let directory = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(directory >= 0)
        defer { close(directory) }
        #expect(flock(directory, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK)
        releaseDispose.continuation.finish()
        await server.waitUntilStopped()
        #expect(try !client.isListening())
    }

    @Test("Throwing disposal hook returns an error and preserves permission-host.json for recovery")
    func throwingDisposePreservesRecoveryState() async throws {
        let home = try HostTestFixture.makeShortDir(prefix: "dispose-err")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = HostTestFixture.paths(in: home)
        let server = PermissionHostServer(paths: paths, onDispose: {
            throw SmithError(code: "cleanup_failed", message: "Could not dispose secondary.",
                              exitCode: .runtimeOrUncertainFailure)
        }, oneShotHandler: { _, _ in .init(exitCode: 0) })
        try server.start()
        let client = PermissionHostClient(paths: paths)
        let failure = await #expect(throws: SmithError.self) { try await client.stopHostAsync() }
        #expect(failure?.code == "cleanup_failed")
        await server.waitUntilStopped()
        #expect(FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Force-stop escalates to SIGKILL on a suspended host and runs onForceCleanup")
    func forceStopKillsSuspendedHostAndRunsCleanup() async throws {
        let binary = try HostTestFixture.cobbleExecutable()
        let home = try HostTestFixture.makeShortDir(prefix: "sigstop")
        defer { try? FileManager.default.removeItem(at: home) }
        let host = try launch(binary, home: home)
        defer {
            if host.isRunning {
                kill(host.processIdentifier, SIGCONT)
                kill(host.processIdentifier, SIGKILL)
            }
        }
        let paths = PermissionHostPaths.default(environment: ["HOME": home.path])
        try #require(try await HostTestFixture.waitUntil(timeout: .seconds(5)) {
            FileManager.default.fileExists(atPath: paths.stateURL.path)
        })
        try #require(kill(host.processIdentifier, SIGSTOP) == 0)
        let cleaned = FlagBox()
        let client = PermissionHostClient(paths: paths, stopDrainMilliseconds: 150)
        let result = try await client.stopHostAsync(force: true, onForceCleanup: { cleaned.set() })
        #expect(result.stopped && result.wasRunning)
        #expect(cleaned.isSet)
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(2)) { !host.isRunning })
        #expect(!FileManager.default.fileExists(atPath: paths.socketURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Client disconnect during a serialized batch cancels remaining items and releases the write lane")
    func clientDisconnectCancelsRemainingBatchWorkAndReleasesWriteLane() async throws {
        let home = try HostTestFixture.makeShortDir(prefix: "batch-dc")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = HostTestFixture.paths(in: home)
        let started = AsyncStream<Void>.makeStream()
        let releaseItem1 = AsyncStream<Void>.makeStream()
        let recorded = ItemRecorder()

        let server = PermissionHostServer(paths: paths, buildCommit: "dc1", busyWaitMilliseconds: 2_000) { req, _ in
            if req.arguments == ["probe"] { return .init(exitCode: 0, stdout: Data("ok".utf8)) }
            for item in ["item-1", "item-2", "item-3"] {
                if Task.isCancelled { break }
                recorded.append(item)
                if item == "item-1" {
                    started.continuation.finish()
                    for await _ in releaseItem1.stream {}
                }
            }
            return .init(exitCode: 0, stdout: Data("done".utf8))
        }
        try server.start()
        defer { Task { await server.stop() } }

        let descriptor = try Self.sendRawWriteRequest(
            socketURL: paths.socketURL,
            request: HostTestFixture.writeRequest(commit: "dc1", cwd: home.path)
        )
        for await _ in started.stream {}
        close(descriptor)
        try await Task.sleep(for: .milliseconds(80))
        releaseItem1.continuation.finish()

        let client = PermissionHostClient(paths: paths, buildCommit: "dc1")
        let probe = try await client.sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite, buildCommit: "dc1",
            callerCwd: home.path, callerInteractiveTTY: false, arguments: ["probe"]
        ))
        #expect(probe.exitCode == 0 && String(data: probe.stdout, encoding: .utf8) == "ok")
        #expect(recorded.values == ["item-1"])
    }

    private static func sendRawWriteRequest(socketURL: URL, request: PermissionHostWireRequest) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let pathBytes = socketURL.path.utf8CString
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: pathBytes.map { UInt8(bitPattern: $0) }) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(connected == 0)
        let payload = try JSONEncoder().encode(request)
        var size = UInt32(payload.count).bigEndian
        _ = withUnsafeBytes(of: &size) { Darwin.write(descriptor, $0.baseAddress!, $0.count) }
        _ = payload.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!, $0.count) }
        return descriptor
    }

    private func launch(_ binary: URL, home: URL) throws -> Process {
        let host = Process()
        host.executableURL = binary
        host.arguments = ["serve-host"]
        host.environment = ProcessInfo.processInfo.environment.merging(["HOME": home.path]) { _, new in new }
        host.standardOutput = FileHandle.nullDevice
        host.standardError = FileHandle.nullDevice
        try host.run()
        return host
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

private final class ItemRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var values: [String] { lock.withLock { items } }
    func append(_ value: String) { lock.withLock { items.append(value) } }
}
