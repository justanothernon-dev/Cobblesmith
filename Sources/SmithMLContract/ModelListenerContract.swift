import Darwin
import Foundation
import SmithCore

public extension ModelListenerXPC {
    /// The idle timeout a listener runs with: the `--idle-timeout` flag, then `ml.listenerIdleTimeout` in
    /// the config file, then 15 minutes. The listener always exits when idle, so `never` is refused.
    static func idleTimeout(flag: String?, config: SmithConfig) throws -> Duration {
        let configured = config.domainConfig(MLSettings.self, for: "ml")?.listenerIdleTimeout
        let (raw, source) = flag.map { ($0, "--idle-timeout") }
            ?? configured.map { ($0, "ml.listenerIdleTimeout") }
            ?? (defaultIdleTimeout, "the default idle timeout")
        guard let seconds = SmithDurationParser.idleTimeoutSeconds(raw)?.seconds, seconds > 0 else {
            throw SmithError(
                code: flag == nil ? "invalid_config" : "usage_error",
                message: "Invalid \(source) \"\(raw)\".",
                exitCode: .usageError,
                remediation: "Use a duration above zero such as 30s, 15m or 2h."
            )
        }
        return .seconds(seconds)
    }

    /// The `ml` section of `~/.config/cobble/config.json`.
    private struct MLSettings: Decodable {
        let listenerIdleTimeout: String?
    }
}

/// The flat singleton `cobble ml listener install|uninstall|status` print.
public struct ModelListenerStatus: Codable, Sendable, Equatable {
    public let label: String
    public let plistPath: String
    public let plistInstalled: Bool
    /// Whether launchd holds the job, and with it the listening socket.
    public let loaded: Bool
    public let running: Bool
    public let pid: Int32?
    /// The listener's own health reply, read only from a listener that is already running.
    package let health: JSONValue?

    package init(plistPath: String, loaded: Bool, listener: DoctorMLReport.Listener) {
        label = MLRuntimePaths.listenerLabel
        self.plistPath = plistPath
        plistInstalled = listener.plistInstalled
        self.loaded = loaded
        running = listener.running
        pid = listener.pid
        health = listener.health
    }
}

/// The Model Listener's launchd job: the one place its job file is written, loaded and removed.
public struct ModelListenerLaunchAgent: Sendable {
    public typealias Launchctl = @Sendable (_ arguments: [String]) async -> (exitCode: Int32, stdout: String)

    private let signingRequirement: @Sendable () throws -> String?

    public let home: URL
    public let userID: UInt32
    private let launchctl: Launchctl
    private let fetchHealth: @Sendable () async -> JSONValue?

    package init(
        home: URL = SmithPaths.homeDirectoryURL(),
        userID: UInt32 = getuid(),
        signingRequirement: @escaping @Sendable () throws -> String? = ModelListenerXPC.localRequirement,
        launchctl: @escaping Launchctl,
        fetchHealth: @escaping @Sendable () async -> JSONValue? = {
            try? await ModelListenerXPCClient.live()?.healthJSON()
        }
    ) {
        self.signingRequirement = signingRequirement
        self.home = home
        self.userID = userID
        self.launchctl = launchctl
        self.fetchHealth = fetchHealth
    }

    public var plistURL: URL { MLRuntimePaths.listenerPlistURL(home: home) }
    public var executableURL: URL { MLRuntimePaths.installedExecutableURL(home: home) }
    private var domainTarget: String { "gui/\(userID)" }
    private var serviceTarget: String { "\(domainTarget)/\(MLRuntimePaths.listenerLabel)" }

    /// launchd registers the Mach service and starts `cobble-ml` only when a client connects, so the job
    /// neither runs at login nor restarts after its idle exit.
    public var propertyList: [String: any Sendable] {
        [
            "Label": MLRuntimePaths.listenerLabel,
            "ProgramArguments": [executableURL.path, "serve"],
            "RunAtLoad": false,
            "KeepAlive": false,
            "ThrottleInterval": 0,
            "MachServices": [MLRuntimePaths.listenerLabel: true]
        ]
    }

    public func plistData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
    }

    /// Writes the job file and, unless `plistOnly`, loads it so launchd starts listening. Installing again
    /// replaces a loaded job, which also restarts a running listener onto the installed `cobble-ml`.
    public func install(plistOnly: Bool = false) async throws -> ModelListenerStatus {
        guard try signingRequirement() != nil else { throw ModelListenerXPC.signingRequired }
        if !plistOnly, !FileManager.default.isExecutableFile(atPath: executableURL.path) {
            throw SmithError(
                code: "capability_not_built",
                message: "The Model Listener runs cobble-ml from \(executableURL.path), which is not installed.",
                exitCode: .usageError,
                remediation: "Install it with scripts/install-macos.sh, then run cobble ml listener install."
            )
        }
        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try plistData().write(to: plistURL, options: .atomic)
        } catch {
            throw failure("listener_install_failed", "Could not write \(plistURL.path): \(error.localizedDescription)")
        }
        guard !plistOnly else { return passiveStatus() }

        try await bootoutIfLoaded()
        // launchd finishes removing a job shortly after bootout returns, and refuses the label until then.
        var outcome = await launchctl(["bootstrap", domainTarget, plistURL.path])
        for _ in 0..<10 where outcome.exitCode != 0 {
            try await Task.sleep(for: .milliseconds(200))
            outcome = await launchctl(["bootstrap", domainTarget, plistURL.path])
        }
        guard outcome.exitCode == 0 else {
            throw failure(
                "listener_install_failed",
                "Installing \(executableURL.path) with plist at \(plistURL.path): "
                    + "launchctl bootstrap exited \(outcome.exitCode): \(Self.trimmed(outcome.stdout))",
                remediation: "Retry with: launchctl bootstrap \(domainTarget) \(plistURL.path)"
            )
        }
        return await status()
    }

    /// Unloads the job, which stops a running listener, and removes the job file. Safe to repeat.
    public func uninstall(plistOnly: Bool = false) async throws -> ModelListenerStatus {
        if !plistOnly { try await bootoutIfLoaded() }
        do {
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
        } catch {
            throw failure(
                "listener_uninstall_failed", "Could not remove \(plistURL.path): \(error.localizedDescription)"
            )
        }
        return plistOnly ? passiveStatus() : await status()
    }

    /// Asks launchd about the job and reads XPC health only from a listener that is already running, so a
    /// dormant listener stays asleep.
    public func status() async -> ModelListenerStatus {
        let printed = await launchctl(["print", serviceTarget])
        let listener = await DoctorMLReport.inspectLiveListener(
            plistInstalled: isPlistInstalled, runLaunchctlPrint: { printed }, fetchHealth: fetchHealth
        )
        return ModelListenerStatus(plistPath: plistURL.path, loaded: printed.exitCode == 0, listener: listener)
    }

    /// What `cobble doctor` reports, or `nil` when no job file is installed and launchd is never asked.
    package func doctorListener() async -> DoctorMLReport.Listener? {
        guard isPlistInstalled else { return nil }
        return await DoctorMLReport.inspectLiveListener(
            plistInstalled: true,
            runLaunchctlPrint: { await launchctl(["print", serviceTarget]) },
            fetchHealth: fetchHealth
        )
    }

    private func bootoutIfLoaded() async throws {
        guard await launchctl(["print", serviceTarget]).exitCode == 0 else { return }
        let result = await launchctl(["bootout", serviceTarget])
        guard result.exitCode == 0 else {
            throw failure("listener_bootout_failed",
                          "Could not unload \(executableURL.path) (plist \(plistURL.path), "
                              + "installed: \(isPlistInstalled)).",
                          remediation: "Run launchctl bootout \(serviceTarget).")
        }
    }

    private var isPlistInstalled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    private func passiveStatus() -> ModelListenerStatus {
        ModelListenerStatus(
            plistPath: plistURL.path, loaded: false,
            listener: DoctorMLReport.Listener(plistInstalled: isPlistInstalled)
        )
    }

    private func failure(_ code: String, _ message: String, remediation: String? = nil) -> SmithError {
        SmithError(code: code, message: message, exitCode: .runtimeOrUncertainFailure, remediation: remediation)
    }

    private static func trimmed(_ output: String) -> String {
        output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
