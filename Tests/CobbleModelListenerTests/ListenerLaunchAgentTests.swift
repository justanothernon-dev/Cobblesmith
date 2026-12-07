import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Model Listener launchd job")
struct ListenerLaunchAgentTests {
    private static func temporaryHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-listener-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private static func installStubRuntime(in home: URL) throws {
        let executable = MLRuntimePaths.installedExecutableURL(home: home)
        try FileManager.default.createDirectory(
            at: executable.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    /// An agent whose `launchctl` is recorded instead of run, answering `print` with `printed`.
    private static func agent(
        home: URL,
        calls: SharedBox<[[String]]>,
        printed: (exitCode: Int32, stdout: String) = (113, "Could not find service"),
        bootstrapFailures: Int = 0,
        healthCalls: SharedBox<Int> = .init(0)
    ) -> ModelListenerLaunchAgent {
        ModelListenerLaunchAgent(
            home: home, userID: 501,
            launchctl: { arguments in
                calls.update { $0.append(arguments) }
                switch arguments.first {
                case "print": return printed
                case "bootstrap":
                    let attempt = calls.value.count { $0.first == "bootstrap" }
                    return attempt <= bootstrapFailures ? (5, "Bootstrap failed: 5: Input/output error") : (0, "")
                default: return (0, "")
                }
            },
            fetchHealth: {
                healthCalls.update { $0 += 1 }
                return .object(["status": .string("ok")])
            }
        )
    }

    @Test("The job file declares an on-demand loopback socket and the installed cobble-ml")
    func plistDeclaresOnDemandLoopbackSocket() throws {
        let home = URL(fileURLWithPath: "/tmp/example-home", isDirectory: true)
        let data = try Self.agent(home: home, calls: .init([])).plistData()
        let plist = try #require(
            try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(plist["Label"] as? String == "dev.cobblesmith.model-listener")
        #expect(plist["ProgramArguments"] as? [String] == [
            "/tmp/example-home/.local/opt/cobble/current/cobble-ml", "serve", "--socket-activated"
        ])
        #expect(plist["RunAtLoad"] as? Bool == false)
        #expect(plist["KeepAlive"] as? Bool == false)
        let sockets = try #require(plist["Sockets"] as? [String: [String: String]])
        #expect(sockets == [
            "CobbleModelListener": ["SockNodeName": "127.0.0.1", "SockServiceName": "30000", "SockType": "stream"]
        ])
        #expect(plist.count == 5)
    }

    @Test("install replaces a loaded job, waits out launchd's teardown, and reports the loaded job")
    func installBootsOutThenBootstraps() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try Self.installStubRuntime(in: home)
        let calls = SharedBox<[[String]]>([])
        let dormant = (Int32(0), "\tstate = not running\n")
        let agent = Self.agent(home: home, calls: calls, printed: dormant, bootstrapFailures: 1)

        let status = try await agent.install()
        let plistPath = MLRuntimePaths.listenerPlistURL(home: home).path
        #expect(calls.value == [
            ["bootout", "gui/501/dev.cobblesmith.model-listener"],
            ["bootstrap", "gui/501", plistPath],
            ["bootstrap", "gui/501", plistPath],
            ["print", "gui/501/dev.cobblesmith.model-listener"]
        ])
        #expect(FileManager.default.fileExists(atPath: plistPath))
        #expect(status.plistPath == plistPath)
        #expect(status.plistInstalled && status.loaded && !status.running)
        #expect(status.pid == nil)
    }

    @Test("install fails before touching launchd when cobble-ml is not installed, or when launchd refuses the job")
    func installFailuresAreTyped() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let calls = SharedBox<[[String]]>([])
        await #expect { try await Self.agent(home: home, calls: calls).install() } throws: { error in
            (error as? SmithError)?.code == "capability_not_built"
        }
        #expect(calls.value.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: MLRuntimePaths.listenerPlistURL(home: home).path))

        try Self.installStubRuntime(in: home)
        await #expect {
            try await Self.agent(home: home, calls: calls, bootstrapFailures: .max).install()
        } throws: { error in
            let failure = error as? SmithError
            return failure?.code == "listener_install_failed" && failure?.message.contains("exited 5") == true
        }
    }

    @Test("--plist-only writes and removes the job file without calling launchctl")
    func plistOnlyNeverCallsLaunchctl() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let calls = SharedBox<[[String]]>([])
        let agent = Self.agent(home: home, calls: calls)

        let installed = try await agent.install(plistOnly: true)
        #expect(installed.plistInstalled && !installed.loaded && !installed.running)
        let removed = try await agent.uninstall(plistOnly: true)
        #expect(!removed.plistInstalled)
        #expect(!FileManager.default.fileExists(atPath: MLRuntimePaths.listenerPlistURL(home: home).path))
        #expect(calls.value.isEmpty)
    }

    @Test("uninstall unloads the job, removes the file, and can be repeated")
    func uninstallBootsOutAndRemoves() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let calls = SharedBox<[[String]]>([])
        let agent = Self.agent(home: home, calls: calls)
        _ = try await agent.install(plistOnly: true)

        for _ in 0..<2 {
            let status = try await agent.uninstall()
            #expect(!status.plistInstalled && !status.loaded && !status.running)
        }
        #expect(calls.value.count { $0 == ["bootout", "gui/501/dev.cobblesmith.model-listener"] } == 2)
    }

    @Test("status reads /health only from a running listener, and doctor asks launchd only when installed")
    func statusNeverWakesADormantListener() async throws {
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let healthCalls = SharedBox(0)
        let calls = SharedBox<[[String]]>([])
        let absent = Self.agent(home: home, calls: calls, healthCalls: healthCalls)
        #expect(await absent.doctorListener() == nil)
        #expect(calls.value.isEmpty)

        _ = try await absent.install(plistOnly: true)
        let dormant = Self.agent(
            home: home, calls: calls, printed: (0, "\tstate = not running\n"), healthCalls: healthCalls
        )
        let dormantStatus = await dormant.status()
        #expect(dormantStatus.loaded && !dormantStatus.running)
        #expect(await dormant.doctorListener() == DoctorMLReport.Listener(plistInstalled: true))
        #expect(healthCalls.value == 0)

        let running = Self.agent(
            home: home, calls: calls, printed: (0, "\tstate = running\n\tpid = 4242\n"), healthCalls: healthCalls
        )
        let runningStatus = await running.status()
        #expect(runningStatus.running && runningStatus.pid == 4242)
        #expect(healthCalls.value == 1)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(runningStatus)) as? [String: Any]
        #expect((encoded?["health"] as? [String: Any])?["status"] as? String == "ok")
    }

    @Test("The idle timeout comes from the flag, then ml.listenerIdleTimeout, then 15 minutes")
    func idleTimeoutResolution() throws {
        let configured = try JSONDecoder().decode(
            SmithConfig.self, from: Data(#"{"ml":{"listenerIdleTimeout":"2m"}}"#.utf8)
        )
        #expect(try ModelListenerEndpoint.idleTimeout(flag: nil, config: .default) == .seconds(900))
        #expect(try ModelListenerEndpoint.idleTimeout(flag: nil, config: configured) == .seconds(120))
        #expect(try ModelListenerEndpoint.idleTimeout(flag: "45s", config: configured) == .seconds(45))
        for refused in ["never", "0s", "soon"] {
            #expect(throws: SmithError.self) {
                try ModelListenerEndpoint.idleTimeout(flag: refused, config: .default)
            }
        }
    }

    @Test("cobble ml listener writes, reports, and removes the job file, and doctor then reports it installed")
    func cliInstallStatusUninstallMatchTheirSchemas() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        let home = try Self.temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        func run(_ arguments: [String]) async throws -> [String: Any] {
            let output = try await TestCLI.runIsolated(cobble, arguments, home: home.path)
            #expect(output.exitCode == 0, "\(arguments): \(output.stdout)")
            if arguments.first == "ml" {
                let violations = try await JSONSchemaChecker.violations(
                    response: output.stdout, command: Array(arguments.prefix(3))
                )
                #expect(violations.isEmpty, "\(violations)")
            }
            return try #require(try JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        }
        let plistPath = MLRuntimePaths.listenerPlistURL(home: home).path

        let installed = try await run(["ml", "listener", "install", "--plist-only"])
        #expect(installed["plistInstalled"] as? Bool == true)
        #expect(installed["plistPath"] as? String == plistPath)
        let plist = try #require(NSDictionary(contentsOfFile: plistPath))
        let program = (plist["ProgramArguments"] as? [String])?.first
        #expect(program == MLRuntimePaths.installedExecutableURL(home: home).path)

        let status = try await run(["ml", "listener", "status"])
        #expect(status["plistInstalled"] as? Bool == true)
        #expect(status["label"] as? String == MLRuntimePaths.listenerLabel)

        let doctor = try await run(["doctor", "--direct"])
        let listener = try #require((doctor["ml"] as? [String: Any])?["listener"] as? [String: Any])
        #expect(listener["plistInstalled"] as? Bool == true)

        let removed = try await run(["ml", "listener", "uninstall", "--plist-only"])
        #expect(removed["plistInstalled"] as? Bool == false)
        #expect(!FileManager.default.fileExists(atPath: plistPath))

        let refused = try await TestCLI.runIsolated(cobble, ["ml", "listener", "install"], home: home.path)
        #expect(refused.exitCode == SmithExitCode.usageError.rawValue)
        #expect(refused.stdout.contains("capability_not_built"))
        #expect(!FileManager.default.fileExists(atPath: plistPath))
    }
}
