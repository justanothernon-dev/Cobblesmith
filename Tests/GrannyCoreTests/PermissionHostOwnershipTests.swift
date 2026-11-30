import Darwin
import Foundation
import GrannyCore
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

    @Test("A forged state record cannot force-stop another Granny host")
    func verifiedForceStop() async throws {
        let binary = try HostTestFixture.grannyExecutable()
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
        let refusal = await #expect(throws: GrannyError.self) { try await client.stopHostAsync(force: true) }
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
        let server = PermissionHostServer(paths: paths, stopDrainMilliseconds: 50, onDispose: {
            try await Task.sleep(for: .milliseconds(300))
        }, oneShotHandler: { _, _ in .init(exitCode: 0) })
        try server.start()
        let client = PermissionHostClient(paths: paths)
        let failure = await #expect(throws: GrannyError.self) { try await client.stopHostAsync() }
        #expect(failure?.exitCode == .permissionOrGuardBlocked && failure?.retrySafe == true)
        let directory = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(directory >= 0)
        defer { close(directory) }
        #expect(flock(directory, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK)
        await server.waitUntilStopped()
        #expect(try !client.isListening())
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
