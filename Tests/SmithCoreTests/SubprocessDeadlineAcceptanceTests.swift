import Foundation
import SmithCore
import SmithSubprocess
import Synchronization
import Testing

@Suite("Subprocess Deadline and Process Replacement Acceptance")
struct SubprocessDeadlineAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("LiveSubprocessRunner collects output on success and cancels stalled child processes on timeout")
    func liveSubprocessRunnerExecutesAndCancelsStalledProcess() async throws {
        let runner = LiveSubprocessRunner()
        let echoResult = try await runner.run(
            SubprocessInvocation(
                executablePath: "/bin/echo",
                arguments: ["hello-subprocess"],
                timeout: .seconds(3)
            )
        )
        #expect(echoResult.exitCode == 0)
        let stdoutText = String(data: echoResult.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(stdoutText == "hello-subprocess")

        let clock = ContinuousClock()
        let started = clock.now
        do {
            _ = try await runner.run(
                SubprocessInvocation(
                    executablePath: "/bin/sleep",
                    arguments: ["30"],
                    timeout: .milliseconds(150)
                )
            )
            Issue.record("Expected /bin/sleep 30 to time out at 150ms")
        } catch let failure as SubprocessFailure {
            guard case .timedOut = failure else {
                Issue.record("Expected .timedOut, got \(failure)")
                return
            }
        }
        let elapsed = started.duration(to: clock.now)
        #expect(elapsed < .seconds(3))
    }

    @Test("Cold Permission Host launch bounds native openApplication inside deadline and returns retry-safe timeout")
    func coldPermissionHostLaunchBoundsStalledNativeLaunchWithinDeadline() async throws {
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-sub-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fakeApp = tempHome.appendingPathComponent("Applications/Cobblesmith.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let capturedEnv = Mutex<[String: String]>([:])
        let capturedArgs = Mutex<[String]>([])
        let paths = PermissionHostPaths.default(environment: ["HOME": tempHome.path])
        let client = PermissionHostClient(
            paths: paths,
            buildCommit: "deadline-test",
            launchTimeout: .milliseconds(180),
            appLauncher: { _, args, env, _ in
                capturedArgs.withLock { $0 = args }
                capturedEnv.withLock { $0 = env }
                // Intentionally never invoke completion to simulate a stalled LaunchServices open.
            },
            appBundleURLOverride: fakeApp
        )
        let request = PermissionHostWireRequest(
            kind: .oneShot,
            lane: .concurrent,
            buildCommit: "deadline-test",
            callerCwd: tempHome.path,
            callerInteractiveTTY: false,
            arguments: ["doctor"]
        )

        let started = ContinuousClock.now
        do {
            _ = try await client.sendOneShot(request)
            Issue.record("Expected cold host launch to fail with permission_host_start_timeout")
        } catch let error as SmithError {
            #expect(error.code == "permission_host_start_timeout")
            #expect(error.retrySafe == true)
        }
        #expect(started.duration(to: ContinuousClock.now) < .seconds(3))
        #expect(capturedArgs.withLock { $0 } == ["serve-host"])
        #expect(capturedEnv.withLock { $0 }["HOME"] == tempHome.path)
    }

    @Test("Cold Permission Host connects as soon as the socket binds even when openApplication never calls back")
    func coldPermissionHostConnectsWithoutWaitingForAppKitCheckIn() async throws {
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-chk-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let fakeApp = tempHome.appendingPathComponent("Applications/Cobblesmith.app", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let paths = PermissionHostPaths.default(environment: ["HOME": tempHome.path])
        let startedServer = Mutex<PermissionHostServer?>(nil)
        let client = PermissionHostClient(
            paths: paths,
            buildCommit: "checkin-test",
            launchTimeout: .seconds(5),
            appLauncher: { _, _, _, _ in
                // Headless serve-host binds the socket immediately while LaunchServices waits for AppKit check-in.
                let server = PermissionHostServer(paths: paths, buildCommit: "checkin-test") { _, _ in
                    PermissionHostOneShotResult(exitCode: 0, stdout: Data("{\"ok\":true}\n".utf8))
                }
                try? server.start()
                startedServer.withLock { $0 = server }
            },
            appBundleURLOverride: fakeApp
        )
        let request = PermissionHostWireRequest(
            kind: .oneShot,
            lane: .concurrent,
            buildCommit: "checkin-test",
            callerCwd: tempHome.path,
            callerInteractiveTTY: false,
            arguments: ["doctor"]
        )

        let started = ContinuousClock.now
        let response = try await client.sendOneShot(request)
        #expect(response.exitCode == 0)
        #expect(started.duration(to: ContinuousClock.now) < .seconds(2))
        let running = startedServer.withLock { $0 }
        await running?.stop()
    }

    @Test("Production Sources replace all raw Process() call sites and attribute swift-subprocess")
    func productionSourcesContainZeroRawProcessSitesAndAttributeDependency() throws {
        let sourcesURL = repoRoot.appendingPathComponent("Sources", isDirectory: true)
        let enumerator = FileManager.default.enumerator(at: sourcesURL, includingPropertiesForKeys: nil)
        while let fileURL = enumerator?.nextObject() as? URL {
            guard fileURL.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            #expect(!text.contains("Process()"), "Unexpected raw Process() in \(fileURL.path)")
        }

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("swift-subprocess"))
    }

    @Test("S-15: Output past 16 MiB on stdout or stderr fails as outputLimitExceeded, not launchFailed",
          arguments: [" 2>/dev/null", " >&2"])
    func liveSubprocessRunnerReportsOutputLimit(redirect: String) async throws {
        let runner = LiveSubprocessRunner()
        let failure = await #expect(throws: SubprocessFailure.self) {
            _ = try await runner.run(SubprocessInvocation(
                executablePath: "/bin/sh",
                arguments: ["-c", "/bin/dd if=/dev/zero bs=1048576 count=17\(redirect)"],
                timeout: .seconds(10)
            ))
        }
        #expect(failure == .outputLimitExceeded(executablePath: "/bin/sh", limit: LiveSubprocessRunner.outputLimit))
        #expect(LiveSubprocessRunner.outputLimit == 16 * 1024 * 1024)
    }

    @Test("S-15: Output within the limit is returned whole, with and without stdin")
    func liveSubprocessRunnerReturnsBoundedOutput() async throws {
        let runner = LiveSubprocessRunner()
        let large = try await runner.run(SubprocessInvocation(
            executablePath: "/bin/sh",
            arguments: ["-c", "/bin/dd if=/dev/zero bs=1048576 count=2 2>/dev/null; echo warn >&2"],
            timeout: .seconds(10)
        ))
        #expect(large.exitCode == 0)
        #expect(large.stdout.count == 2 * 1024 * 1024)
        #expect(large.stderr == Data("warn\n".utf8))

        let piped = try await runner.run(SubprocessInvocation(
            executablePath: "/bin/cat", stdinData: Data("fixture-input".utf8), timeout: .seconds(5)
        ))
        #expect(piped.stdout == Data("fixture-input".utf8))
    }
}
