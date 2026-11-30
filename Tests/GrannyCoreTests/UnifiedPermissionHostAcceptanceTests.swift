import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("Unified Warm Permission Host Socket Acceptance")
struct UnifiedPermissionHostAcceptanceTests {
    @Test("Config supports hostIdleTimeout, secondaryIdleTimeout, primaryInstance, fallbacks, 0s, never, validation")
    func configDualWarmthTimersFallbackAndValidation() throws {
        let defaults = GrannyConfig.default
        #expect(defaults.resolvedHostIdleSeconds == 7200)
        #expect(defaults.messages.resolvedSecondaryIdleSeconds == 1800)
        #expect(defaults.messages.primaryInstance == false)
        #expect(GrannyDurationParser.idleTimeoutSeconds("0s")?.seconds == 0)
        #expect(GrannyDurationParser.idleTimeoutSeconds("never")?.seconds == nil)
        #expect(GrannyDurationParser.idleTimeoutSeconds("-5s") == nil)

        let dir = try HostTestFixture.makeShortDir(prefix: "cfg")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fallbackURL = dir.appendingPathComponent("fallback.json")
        try Data(#"{"writeHostIdleSeconds": 90, "messages": {"writeHostIdleTimeout": "4m"}}"#.utf8)
            .write(to: fallbackURL)
        let fallback = try GrannyConfigLoader.load(from: fallbackURL)
        #expect(fallback.resolvedHostIdleSeconds == 240)
        #expect(fallback.messages.resolvedSecondaryIdleSeconds == 1800)

        let overrideURL = dir.appendingPathComponent("override.json")
        let overrideJSON = """
        {"hostIdleTimeout":"0s","writeHostIdleSeconds":90,
         "messages":{"writeHostIdleTimeout":"4m","secondaryIdleTimeout":"never","primaryInstance":true}}
        """
        try Data(overrideJSON.utf8).write(to: overrideURL)
        let overridden = try GrannyConfigLoader.load(from: overrideURL)
        #expect(overridden.resolvedHostIdleSeconds == 0)
        #expect(overridden.messages.resolvedSecondaryIdleSeconds == nil)
        #expect(overridden.messages.primaryInstance == true)

        for badJSON in [
            #"{"hostIdleTimeout": "-5s"}"#,
            #"{"hostIdleTimeout": "5 minutes"}"#,
            #"{"messages": {"secondaryIdleTimeout": "forever"}}"#,
            #"{"messages": {"secondaryIdleTimeout": "0"}}"#
        ] {
            let badURL = dir.appendingPathComponent("bad-\(UUID().uuidString.prefix(6)).json")
            try Data(badJSON.utf8).write(to: badURL)
            let err = #expect(throws: GrannyError.self) { _ = try GrannyConfigLoader.load(from: badURL) }
            #expect(err?.code == "invalid_config" && err?.exitCode == .usageError)
        }

        let originalCwd = FileManager.default.currentDirectoryPath
        let resolved = GrannyPaths.resolvePath("notes/reply.txt", relativeTo: "/tmp/caller-dir")
        #expect(resolved == "/tmp/caller-dir/notes/reply.txt")
        #expect(GrannyPaths.resolvePath("/var/tmp/abs.txt", relativeTo: "/tmp/caller-dir") == "/var/tmp/abs.txt")
        #expect(FileManager.default.currentDirectoryPath == originalCwd)
    }

    @Test("Socket uses 0600 permissions, 0700 state dir, exclusive flock, atomic state file, and HOME isolation")
    func socketPermissionsFlockContentionAndHomeIsolation() async throws {
        let homeA = try HostTestFixture.makeShortDir(prefix: "ha")
        let homeB = try HostTestFixture.makeShortDir(prefix: "hb")
        defer {
            try? FileManager.default.removeItem(at: homeA)
            try? FileManager.default.removeItem(at: homeB)
        }

        let pathsA = PermissionHostPaths.default(environment: ["HOME": homeA.path])
        let pathsB = PermissionHostPaths.default(environment: ["HOME": homeB.path])
        #expect(pathsA.socketURL.path == homeA.appendingPathComponent(".local/state/granny/permission-host.sock").path)
        #expect(pathsA.stateURL.path == homeA.appendingPathComponent(".local/state/granny/permission-host.json").path)

        let serverA = PermissionHostServer(
            paths: pathsA, buildCommit: "commit-a",
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data("A".utf8)) }
        )
        let serverB = PermissionHostServer(
            paths: pathsB, buildCommit: "commit-b",
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data("B".utf8)) }
        )
        try serverA.start()
        try serverB.start()
        defer { Task { await serverA.stop(); await serverB.stop() } }

        #expect(HostTestFixture.posixMode(pathsA.socketURL.deletingLastPathComponent().path) == 0o700)
        #expect(HostTestFixture.posixMode(pathsA.socketURL.path) == 0o600)
        let record = try JSONDecoder().decode(PermissionHostStateRecord.self, from: Data(contentsOf: pathsA.stateURL))
        #expect(record.hostPid == getpid() && record.buildCommit == "commit-a")

        let contender = PermissionHostServer(
            paths: pathsA, buildCommit: "commit-a",
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0, stdout: Data("dup".utf8)) }
        )
        #expect(throws: Error.self) { try contender.start() }

        let clientA = PermissionHostClient(paths: pathsA, buildCommit: "commit-a")
        let clientB = PermissionHostClient(paths: pathsB, buildCommit: "commit-b")
        let resA = try await clientA.sendOneShot(HostTestFixture.readRequest(commit: "commit-a", cwd: homeA.path))
        let resB = try await clientB.sendOneShot(HostTestFixture.readRequest(commit: "commit-b", cwd: homeB.path))
        #expect(String(data: resA.stdout, encoding: .utf8) == "A")
        #expect(String(data: resB.stdout, encoding: .utf8) == "B")
        #expect((try await clientA.stopHostAsync()).wasRunning)
        #expect((try await clientB.stopHostAsync()).wasRunning)
    }

    @Test("Concurrent reads never block behind a slow serialized write while contending writes fail retry-safely")
    func concurrentReadsNeverBlockBehindSlowSerializedWrite() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "conc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let tracker = ConcurrencyTracker()
        let writeEntered = AsyncStream<Void>.makeStream()
        let releaseWrite = AsyncStream<Void>.makeStream()

        let server = PermissionHostServer(
            paths: paths, buildCommit: "c1", busyWaitMilliseconds: 80,
            oneShotHandler: { req, ctx in
                if req.lane == .serializedWrite {
                    tracker.enterWrite()
                    writeEntered.continuation.finish()
                    for await _ in releaseWrite.stream {}
                    tracker.leaveWrite()
                    return PermissionHostWireResponse(exitCode: 0, stdout: Data("write-ok".utf8))
                }
                tracker.recordRead(duringWrite: tracker.isWriteActive)
                let summary = "\(ctx.callerCwd)|\(ctx.callerInteractiveTTY)"
                return PermissionHostWireResponse(exitCode: 0, stdout: Data(summary.utf8))
            }
        )
        try server.start()
        let client = PermissionHostClient(paths: paths, buildCommit: "c1")

        async let slowWrite = client.sendOneShot(HostTestFixture.writeRequest(commit: "c1", cwd: "/tmp/write-dir"))
        for await _ in writeEntered.stream {}

        async let firstRead = client.sendOneShot(HostTestFixture.readRequest(commit: "c1", cwd: "/tmp/r1", tty: true))
        async let secondRead = client.sendOneShot(HostTestFixture.readRequest(commit: "c1", cwd: "/tmp/r2"))
        async let thirdRead = client.sendOneShot(HostTestFixture.readRequest(commit: "c1", cwd: "/tmp/r3"))

        let busyError = await #expect(throws: GrannyError.self) {
            _ = try await client.sendOneShot(HostTestFixture.writeRequest(commit: "c1", cwd: "/tmp/w2"))
        }
        #expect(busyError?.exitCode == .permissionOrGuardBlocked && busyError?.retrySafe == true)

        let (resOne, resTwo, resThree) = try await (firstRead, secondRead, thirdRead)
        releaseWrite.continuation.finish()
        let writeRes = try await slowWrite
        #expect(String(data: resOne.stdout, encoding: .utf8) == "/tmp/r1|true")
        #expect(String(data: resTwo.stdout, encoding: .utf8) == "/tmp/r2|false")
        #expect(String(data: resThree.stdout, encoding: .utf8) == "/tmp/r3|false")
        #expect(String(data: writeRes.stdout, encoding: .utf8) == "write-ok")
        #expect(tracker.readsCompletedDuringWrite == 3 && tracker.maxConcurrentWrites == 1)
        _ = try await client.stopHostAsync()
    }

    @Test("Active stream keeps host alive past idle timeout and cancels promptly on POLLHUP disconnect")
    func streamingKeepsHostAliveAndCancelsOnDisconnect() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "strm")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let configURL = dir.appendingPathComponent("config.json")
        // Arm a long initial idle window so the server cannot expire before the stream connects on a busy runner.
        try Data(#"{"hostIdleTimeout": "30s"}"#.utf8).write(to: configURL)

        let streamState = StreamSignalState()
        let server = PermissionHostServer(
            paths: paths, configURL: configURL, buildCommit: "c-stream",
            oneShotHandler: { _, _ in PermissionHostWireResponse(exitCode: 0) },
            streamHandler: { _, _, emit in
                emit(#"{"event":"ready"}"#)
                var seq = 0
                while !Task.isCancelled {
                    seq += 1
                    emit("{\"event\":\"tick\",\"seq\":\(seq)}")
                    try? await Task.sleep(for: .milliseconds(50))
                }
                streamState.markCancelled()
                return 0
            }
        )
        try server.start()
        // Switch to a 1s idle timeout right before the stream connects; the server reloads config on request arrival.
        try Data(#"{"hostIdleTimeout": "1s"}"#.utf8).write(to: configURL, options: .atomic)

        let client = PermissionHostClient(paths: paths, buildCommit: "c-stream")
        let startedAt = ContinuousClock.now
        let exitCode = try await client.sendStreaming(
            HostTestFixture.streamRequest(commit: "c-stream", cwd: dir.path),
            onLine: { line in streamState.append(line) },
            shouldTerminate: {
                streamState.lineCount >= 3 && (ContinuousClock.now - startedAt) >= .milliseconds(1200)
            }
        )
        #expect(exitCode == 0 && streamState.lineCount >= 3)
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(5)) { streamState.wasCancelled })
        #expect(try await HostTestFixture.waitUntil(timeout: .seconds(5)) { (try? client.isListening()) == false })
    }
}
