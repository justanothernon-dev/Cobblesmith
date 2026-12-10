import Darwin
import SmithTestSupport
import Foundation
@testable import SmithCore
import Testing
import os

@Suite("Unified Warm Permission Host Lifecycle Acceptance")
struct UnifiedHostLifecycleAcceptanceTests {
    @Test("Commit mismatch drains active streams, waits for active write, and rotates transparently")
    func commitMismatchDrainsStreamsAndRotates() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "rot1")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let state = RotationTracker()
        let writeEntered = AsyncStream<Void>.makeStream()

        let oldServer = PermissionHostServer(
            paths: paths, buildCommit: "commit-old", stopDrainMilliseconds: 5000,
            onDispose: { state.incrementDispose() },
            oneShotHandler: { req, _ in
                if req.lane == .serializedWrite {
                    writeEntered.continuation.finish()
                    try? await Task.sleep(for: .milliseconds(250))
                    return PermissionHostWireResponse(exitCode: 0, stdout: Data("receipt-preserved".utf8))
                }
                return PermissionHostWireResponse(exitCode: 0, stdout: Data("old".utf8))
            },
            streamHandler: { _, _, emit in
                emit("stream-started")
                while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
                state.markStreamClosed()
                return 0
            }
        )
        try oldServer.start()

        let oldClient = PermissionHostClient(paths: paths, buildCommit: "commit-old")
        let streamTask = Task {
            try await oldClient.sendStreaming(HostTestFixture.streamRequest(commit: "commit-old", cwd: dir.path),
                                              onLine: { _ in state.markStreamLine() })
        }
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(10)) { state.sawStreamLine })

        async let activeWrite = oldClient.sendOneShot(HostTestFixture.writeRequest(commit: "commit-old", cwd: dir.path))
        for await _ in writeEntered.stream {}

        let newClient = PermissionHostClient(
            paths: paths, buildCommit: "commit-new", stopDrainMilliseconds: 5000,
            spawner: { spawnPaths in
                state.incrementSpawn()
                let replacement = PermissionHostServer(paths: spawnPaths, buildCommit: "commit-new") { _, _ in
                    PermissionHostWireResponse(exitCode: 0, stdout: Data("new-host".utf8))
                }
                try replacement.start()
                state.hold(replacement)
            }
        )
        let rotated = try await newClient.sendOneShot(HostTestFixture.readRequest(commit: "commit-new", cwd: dir.path))
        let writeRes = try await activeWrite
        _ = try? await streamTask.value

        #expect(String(data: rotated.stdout, encoding: .utf8) == "new-host")
        #expect(String(data: writeRes.stdout, encoding: .utf8) == "receipt-preserved")
        #expect(state.streamClosed && state.disposeCount == 1 && state.spawnCount == 1)
        _ = try await newClient.stopHostAsync()
    }

    @Test("Commit mismatch refuses to SIGKILL an active write exceeding drain and returns exit 4 retrySafe")
    func commitMismatchRefusesSigkillWhenWriteExceedsDrain() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "rot2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let state = RotationTracker()
        let writeEntered = AsyncStream<Void>.makeStream()
        let releaseWrite = AsyncStream<Void>.makeStream()

        let oldServer = PermissionHostServer(
            paths: paths, buildCommit: "commit-old", stopDrainMilliseconds: 120,
            oneShotHandler: { req, _ in
                if req.lane == .serializedWrite {
                    writeEntered.continuation.finish()
                    for await _ in releaseWrite.stream {}
                    return PermissionHostWireResponse(exitCode: 0, stdout: Data("still-delivered".utf8))
                }
                return PermissionHostWireResponse(exitCode: 0, stdout: Data("old".utf8))
            }
        )
        try oldServer.start()

        let oldClient = PermissionHostClient(paths: paths, buildCommit: "commit-old")
        async let slowWrite = oldClient.sendOneShot(HostTestFixture.writeRequest(commit: "commit-old", cwd: dir.path))
        for await _ in writeEntered.stream {}

        let newClient = PermissionHostClient(
            paths: paths, buildCommit: "commit-new", stopDrainMilliseconds: 120,
            spawner: { _ in state.incrementSpawn() }
        )
        let err = await #expect(throws: SmithError.self) {
            _ = try await newClient.sendOneShot(HostTestFixture.readRequest(commit: "commit-new", cwd: dir.path))
        }
        #expect(err?.exitCode == .permissionOrGuardBlocked && err?.retrySafe == true)
        #expect(state.spawnCount == 0)

        releaseWrite.continuation.finish()
        let writeRes = try await slowWrite
        #expect(writeRes.exitCode == 0 && String(data: writeRes.stdout, encoding: .utf8) == "still-delivered")
        _ = try? await oldClient.stopHostAsync()
    }

    @Test("Zero-second idle timeout exits immediately and live config.json reload reschedules timers without restart")
    func idleExpiryZeroSecondsAndLiveConfigReload() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "idle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let zeroPaths = HostTestFixture.paths(in: dir, prefix: "zero")
        let zeroCfg = dir.appendingPathComponent("zero-config.json")
        try Data(#"{"hostIdleTimeout": "0s"}"#.utf8).write(to: zeroCfg)
        let state = RotationTracker()
        let zeroServer = PermissionHostServer(
            paths: zeroPaths, configURL: zeroCfg, buildCommit: "c-zero",
            onDispose: { state.incrementDispose() },
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data("once".utf8)) }
        )
        try zeroServer.start()
        let zeroClient = PermissionHostClient(paths: zeroPaths, buildCommit: "c-zero")
        let zeroRes = try await zeroClient.sendOneShot(HostTestFixture.readRequest(commit: "c-zero", cwd: dir.path))
        #expect(String(data: zeroRes.stdout, encoding: .utf8) == "once")
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(2)) { (try? zeroClient.isListening()) == false })
        #expect(state.disposeCount == 1)

        let reloadPaths = HostTestFixture.paths(in: dir, prefix: "reload")
        let reloadCfg = dir.appendingPathComponent("reload-config.json")
        try Data(#"{"hostIdleTimeout": "never"}"#.utf8).write(to: reloadCfg)
        let observedSeconds = ReloadObserver()
        let reloadServer = PermissionHostServer(
            paths: reloadPaths, configURL: reloadCfg, buildCommit: "c-reload",
            onConfigReload: { cfg in observedSeconds.record(cfg.resolvedHostIdleSeconds) },
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data("ok".utf8)) }
        )
        try reloadServer.start()
        let reloadClient = PermissionHostClient(paths: reloadPaths, buildCommit: "c-reload")
        _ = try await reloadClient.sendOneShot(HostTestFixture.readRequest(commit: "c-reload", cwd: dir.path))
        try await Task.sleep(for: .milliseconds(250))
        #expect(try reloadClient.isListening())

        try await Task.sleep(for: .milliseconds(1100))
        try Data(#"{"hostIdleTimeout": "1s"}"#.utf8).write(to: reloadCfg, options: .atomic)
        _ = try await reloadClient.sendOneShot(HostTestFixture.readRequest(commit: "c-reload", cwd: dir.path))
        #expect(observedSeconds.last == 1)
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(3)) {
            (try? reloadClient.isListening()) == false
        })
    }

    @Test("S-08 active warm background work survives the host idle deadline")
    func warmBackgroundWorkSurvivesIdleDeadline() async throws {
        let directory = try HostTestFixture.makeShortDir(prefix: "work")
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = HostTestFixture.paths(in: directory)
        let config = directory.appendingPathComponent("config.json")
        try Data(#"{"hostIdleTimeout":"0s"}"#.utf8).write(to: config)
        let active = OSAllocatedUnfairLock(initialState: true)
        let server = PermissionHostServer(
            paths: paths, configURL: config, buildCommit: "warm-work-fixture",
            hasActiveBackgroundWork: { active.withLock { $0 } },
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data()) }
        )
        try server.start()
        let client = PermissionHostClient(paths: paths, buildCommit: "warm-work-fixture")
        _ = try await client.sendOneShot(HostTestFixture.readRequest(commit: "warm-work-fixture", cwd: directory.path))
        try await Task.sleep(for: .milliseconds(200))
        #expect(try client.isListening())

        active.withLock { $0 = false }
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(3)) { (try? client.isListening()) == false })
        await server.stop()
    }

    @Test("Top-level cobble stop-host and hidden cobble serve-host manage the unified socket lifecycle")
    func cliServeHostAndTopLevelStopHostLifecycle() async throws {
        let binaryURL = try TestCLI.executable()
        let help = try await TestCLI.run(binaryURL, ["--help"], home: nil)
        #expect(help.exitCode == 0 && help.stdout.contains("stop-host") && !help.stdout.contains("serve-host"))

        let tempHome = try HostTestFixture.makeShortDir(prefix: "cli")
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let coldStop = try await TestCLI.run(
            binaryURL, ["stop-host"], home: tempHome.path
        )
        #expect(coldStop.exitCode == 0)
        #expect(coldStop.stdout.contains(#""stopped":true"#) && coldStop.stdout.contains(#""wasRunning":false"#))

        let host = try await TestPermissionHost.start(executable: binaryURL, home: tempHome)
        defer { host.stop() }

        let paths = PermissionHostPaths.default(environment: ["HOME": tempHome.path])
        let client = PermissionHostClient(paths: paths)
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(10)) { (try? client.isListening()) == true })
        #expect(HostTestFixture.posixMode(paths.socketURL.path) == 0o600)

        try await Task.sleep(for: .milliseconds(200))
        #expect(host.isRunning)

        let warmStop = try await TestCLI.run(
            binaryURL, ["stop-host"], home: tempHome.path
        )
        #expect(warmStop.exitCode == 0)
        #expect(warmStop.stdout.contains(#""stopped":true"#) && warmStop.stdout.contains(#""wasRunning":true"#))
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(5)) { !host.isRunning })
        #expect(host.terminationStatus == 0 && !FileManager.default.fileExists(atPath: paths.socketURL.path))
    }

    @Test("S-02: Idle expires under isListening probes, defers during handshake, and stop-host finishes fast")
    func handshakeAccountingIdleExpiryAndImmediateStopHost() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "hsk")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Repeated isListening() probes must NOT renew the idle deadline.
        let pollPaths = HostTestFixture.paths(in: dir, prefix: "poll")
        let pollCfg = dir.appendingPathComponent("poll-config.json")
        try Data(#"{"hostIdleTimeout": "1s"}"#.utf8).write(to: pollCfg)
        let pollServer = PermissionHostServer(
            paths: pollPaths, configURL: pollCfg, buildCommit: "hsk-v1",
            oneShotHandler: { _, _ in .init(exitCode: 0) }
        )
        try pollServer.start()
        let pollClient = PermissionHostClient(paths: pollPaths, buildCommit: "hsk-v1")
        let pollStart = ContinuousClock.now
        var expired = false
        while pollStart.duration(to: ContinuousClock.now) < .seconds(3) {
            if (try? pollClient.isListening()) == false { expired = true; break }
            try await Task.sleep(for: .milliseconds(120))
        }
        #expect(expired, "Host idle timer should expire despite isListening() probes")

        // 2. An in-flight handshake prevents disposal when the idle timer fires, and disconnecting releases it.
        let holdPaths = HostTestFixture.paths(in: dir, prefix: "hold")
        let holdCfg = dir.appendingPathComponent("hold-config.json")
        try Data(#"{"hostIdleTimeout": "1s"}"#.utf8).write(to: holdCfg)
        let disposeState = RotationTracker()
        let holdServer = PermissionHostServer(
            paths: holdPaths, configURL: holdCfg, buildCommit: "hsk-v1",
            onDispose: { disposeState.incrementDispose() },
            oneShotHandler: { _, _ in .init(exitCode: 0) }
        )
        try holdServer.start()
        let holdClient = PermissionHostClient(paths: holdPaths, buildCommit: "hsk-v1")
        var peer: PermissionHostSocket? = try PermissionHostSocket.connected(to: holdPaths.socketURL)
        try await Task.sleep(for: .milliseconds(1_250))
        #expect(disposeState.disposeCount == 0, "Host must not dispose while handshake is in flight")
        peer?.disconnect()
        peer = nil
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(3)) {
            (try? holdClient.isListening()) == false
        })
        #expect(disposeState.disposeCount == 1)

        // 3. Idle stop-host returns immediately without waiting on itself.
        let stopPaths = HostTestFixture.paths(in: dir, prefix: "stp")
        let stopServer = PermissionHostServer(
            paths: stopPaths, buildCommit: "hsk-v1", stopDrainMilliseconds: 5_000,
            oneShotHandler: { _, _ in .init(exitCode: 0) }
        )
        try stopServer.start()
        let stopClient = PermissionHostClient(paths: stopPaths, buildCommit: "hsk-v1", stopDrainMilliseconds: 5_000)
        let stopStart = ContinuousClock.now
        let stopped = try await stopClient.stopHostAsync()
        #expect(stopped.stopped && stopped.wasRunning)
        #expect(stopStart.duration(to: ContinuousClock.now) < .seconds(2))
    }
}
