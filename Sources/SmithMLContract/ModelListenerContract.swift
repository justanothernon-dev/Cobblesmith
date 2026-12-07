import Darwin
import Foundation
import SmithCore

/// Where the Model Listener is reached and how long it stays up, shared by `cobble` and `cobble-ml`.
public enum ModelListenerEndpoint {
    public static let port = 30_000
    public static let defaultIdleTimeout = "15m"
    /// The largest request body `POST /v1/audio/transcriptions` accepts: 100 MB.
    public static let maxAudioUploadBytes = 104_857_600
    /// The speech-to-text model the listener serves.
    public static let transcriptionModelID = "parakeet-ultra"
    /// Points `cobble` at a listener on another loopback port, for tests and local development.
    public static let baseURLOverrideVariable = "COBBLE_ML_LISTENER_URL"

    public static var defaultBaseURL: URL {
        URL(string: "http://127.0.0.1:\(port)") ?? URL(fileURLWithPath: "/")
    }

    /// The listener `cobble` should try first: a loopback override when one is set, the standard address
    /// when the listener's launchd job is installed, and `nil` when there is no listener to use.
    public static func resolve(
        home: URL = SmithPaths.homeDirectoryURL(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        if let raw = environment[baseURLOverrideVariable], let url = URL(string: raw),
           url.scheme == "http", let host = url.host, host == "127.0.0.1" || host == "localhost" {
            return url
        }
        let installed = FileManager.default.fileExists(atPath: MLRuntimePaths.listenerPlistURL(home: home).path)
        return installed ? defaultBaseURL : nil
    }

    /// The idle timeout a listener runs with: the `--idle-timeout` flag, then `ml.listenerIdleTimeout` in
    /// the config file, then 15 minutes. The listener always exits when idle, so `never` is refused.
    public static func idleTimeout(flag: String?, config: SmithConfig) throws -> Duration {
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

    public static let socketName = "CobbleModelListener"

    public let home: URL
    public let userID: UInt32
    private let launchctl: Launchctl
    private let fetchHealth: @Sendable () async -> JSONValue?

    package init(
        home: URL = SmithPaths.homeDirectoryURL(),
        userID: UInt32 = getuid(),
        launchctl: @escaping Launchctl,
        fetchHealth: @escaping @Sendable () async -> JSONValue? = { await ModelListenerClient().healthJSON() }
    ) {
        self.home = home
        self.userID = userID
        self.launchctl = launchctl
        self.fetchHealth = fetchHealth
    }

    public var plistURL: URL { MLRuntimePaths.listenerPlistURL(home: home) }
    public var executableURL: URL { MLRuntimePaths.installedExecutableURL(home: home) }
    private var domainTarget: String { "gui/\(userID)" }
    private var serviceTarget: String { "\(domainTarget)/\(MLRuntimePaths.listenerLabel)" }

    /// launchd binds the loopback socket and starts `cobble-ml` only when a client connects, so the job
    /// neither runs at login nor restarts after its idle exit.
    public var propertyList: [String: any Sendable] {
        [
            "Label": MLRuntimePaths.listenerLabel,
            "ProgramArguments": [executableURL.path, "serve", "--socket-activated"],
            "RunAtLoad": false,
            "KeepAlive": false,
            "Sockets": [
                Self.socketName: [
                    "SockNodeName": "127.0.0.1",
                    "SockServiceName": String(ModelListenerEndpoint.port),
                    "SockType": "stream"
                ]
            ]
        ]
    }

    public func plistData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
    }

    /// Writes the job file and, unless `plistOnly`, loads it so launchd starts listening. Installing again
    /// replaces a loaded job, which also restarts a running listener onto the installed `cobble-ml`.
    public func install(plistOnly: Bool = false) async throws -> ModelListenerStatus {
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

        _ = await launchctl(["bootout", serviceTarget])
        // launchd finishes removing a job shortly after bootout returns, and refuses the label until then.
        var outcome = await launchctl(["bootstrap", domainTarget, plistURL.path])
        for _ in 0..<10 where outcome.exitCode != 0 {
            try await Task.sleep(for: .milliseconds(200))
            outcome = await launchctl(["bootstrap", domainTarget, plistURL.path])
        }
        guard outcome.exitCode == 0 else {
            throw failure(
                "listener_install_failed",
                "launchctl bootstrap exited \(outcome.exitCode): \(Self.trimmed(outcome.stdout))",
                remediation: "Retry with: launchctl bootstrap \(domainTarget) \(plistURL.path)"
            )
        }
        return await status()
    }

    /// Unloads the job, which stops a running listener, and removes the job file. Safe to repeat.
    public func uninstall(plistOnly: Bool = false) async throws -> ModelListenerStatus {
        if !plistOnly { _ = await launchctl(["bootout", serviceTarget]) }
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

    /// Asks launchd about the job and reads `/health` only from a listener that is already running, so a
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
