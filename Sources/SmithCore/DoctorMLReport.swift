import Foundation

/// Where the optional `cobble-ml` runtime and its passive state live on disk.
public enum MLRuntimePaths {
    public static let executableName = "cobble-ml"
    public static let listenerLabel = "dev.cobblesmith.model-listener"
    public static let buildCommand = "swift build -c release --product cobble-ml"

    public static func installedExecutableURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        home.appendingPathComponent(".local/opt/cobble/current/\(executableName)")
    }

    public static func listenerPlistURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(listenerLabel).plist")
    }

    public static func semanticIndexURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        home.appendingPathComponent(".local/state/cobble/semantic-index.sqlite")
    }

    /// Lookup order: beside the invoked executable (as invoked, then with symlinks resolved), the installed
    /// copy under the home directory, then `PATH`.
    public static func executableCandidates(
        invokedExecutable: URL?, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [URL] {
        var candidates: [URL] = []
        if let invokedExecutable {
            let invoked = invokedExecutable.standardizedFileURL
            for executable in [invoked.resolvingSymlinksInPath(), invoked] {
                candidates.append(executable.deletingLastPathComponent().appendingPathComponent(executableName))
            }
        }
        candidates.append(installedExecutableURL(home: SmithPaths.homeDirectoryURL(environment: environment)))
        for directory in (environment["PATH"] ?? "").split(separator: ":") where !directory.isEmpty {
            candidates.append(URL(fileURLWithPath: String(directory), isDirectory: true)
                .appendingPathComponent(executableName))
        }
        var seen: Set<String> = []
        return candidates.filter { seen.insert($0.path).inserted }
    }

    public static func locateExecutable(
        invokedExecutable: URL?, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        executableCandidates(invokedExecutable: invokedExecutable, environment: environment).first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }
}

/// What the caller learned about an installed `cobble-ml` without loading a model or waking its listener.
public struct MLRuntimeObservation: Sendable, Equatable {
    public let binaryPath: String?
    public let commit: String?
    public let traits: [String]
    public let cachedModels: [String]

    public static let absent = MLRuntimeObservation(binaryPath: nil, commit: nil, traits: [], cachedModels: [])

    public init(binaryPath: String?, commit: String?, traits: [String], cachedModels: [String]) {
        self.binaryPath = binaryPath
        self.commit = commit
        self.traits = traits
        self.cachedModels = cachedModels
    }
}

/// Passive status of the optional local ML runtime, reported under `ml` by `cobble doctor`.
public struct DoctorMLReport: Codable, Sendable, Equatable {
    /// The on-demand Model Listener's launchd job.
    public struct Listener: Codable, Sendable, Equatable {
        public let plistInstalled: Bool
        public let running: Bool
        public let pid: Int32?
        /// The listener's own health reply, read only from a listener that is already running.
        package let health: JSONValue?

        public init(plistInstalled: Bool = false, running: Bool = false, pid: Int32? = nil) {
            self.plistInstalled = plistInstalled
            self.running = running
            self.pid = pid
            self.health = nil
        }

        package init(
            plistInstalled: Bool = false,
            running: Bool = false,
            pid: Int32? = nil,
            health: JSONValue?
        ) {
            self.plistInstalled = plistInstalled
            self.running = running
            self.pid = pid
            self.health = health
        }
    }

    public struct SemanticIndex: Codable, Sendable, Equatable {
        public let present: Bool
        public let syncedAt: String?
        public let vectorSpaceId: String?

        public init(present: Bool = false, syncedAt: String? = nil, vectorSpaceId: String? = nil) {
            self.present = present
            self.syncedAt = syncedAt
            self.vectorSpaceId = vectorSpaceId
        }
    }

    public let binaryPath: String?
    public let commit: String?
    /// `false` when `cobble-ml` is absent or was built from a different commit than `cobble`.
    public let versionMatches: Bool
    public let traits: [String]
    /// SPDX identifiers of the third-party code the installed `cobble-ml` links, given its traits.
    public let licenses: [String]
    public let cachedModels: [String]
    public let listener: Listener
    public let semanticIndex: SemanticIndex

    public init(
        observation: MLRuntimeObservation = .absent,
        cobbleCommit: String = SmithCore.buildCommit,
        listener: Listener = Listener(),
        semanticIndex: SemanticIndex = SemanticIndex()
    ) {
        binaryPath = observation.binaryPath
        commit = observation.commit
        versionMatches = observation.commit == cobbleCommit
        traits = observation.traits
        licenses = observation.binaryPath == nil ? [] : Self.licenses(forTraits: observation.traits)
        cachedModels = observation.cachedModels
        self.listener = listener
        self.semanticIndex = semanticIndex
    }

    /// Reads only file presence under `home`: it never contacts launchd, the listener's socket, or the network.
    /// `listener` is what the caller already learned from `inspectLiveListener`, and `semanticIndex` what it
    /// read from the Semantic Index file; both are reported as given.
    public static func inspect(
        observation: MLRuntimeObservation, home: URL = SmithPaths.homeDirectoryURL(), listener: Listener? = nil,
        semanticIndex: SemanticIndex? = nil
    ) -> DoctorMLReport {
        let files = FileManager.default
        return DoctorMLReport(
            observation: observation,
            listener: listener ?? Listener(
                plistInstalled: files.fileExists(atPath: MLRuntimePaths.listenerPlistURL(home: home).path)
            ),
            semanticIndex: semanticIndex ?? SemanticIndex(
                present: files.fileExists(atPath: MLRuntimePaths.semanticIndexURL(home: home).path)
            )
        )
    }

    /// Probes `launchctl print` first and fetches `/health` only when a live PID is already running.
    /// Connecting to a dormant listener's socket would make launchd start it, so without a PID nothing
    /// connects.
    package static func inspectLiveListener(
        plistInstalled: Bool,
        runLaunchctlPrint: @Sendable () async -> (exitCode: Int32, stdout: String),
        fetchHealth: @Sendable () async -> JSONValue?
    ) async -> Listener {
        guard plistInstalled else { return Listener() }
        let printed = await runLaunchctlPrint()
        guard printed.exitCode == 0, let pid = runningPID(inLaunchctlPrint: printed.stdout) else {
            return Listener(plistInstalled: true)
        }
        return Listener(plistInstalled: true, running: true, pid: pid, health: await fetchHealth())
    }

    /// The `pid = <N>` line `launchctl print` shows for a job with a live process.
    static func runningPID(inLaunchctlPrint output: String) -> Int32? {
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 3, fields[0] == "pid", fields[1] == "=", let pid = Int32(fields[2]), pid > 0 {
                return pid
            }
        }
        return nil
    }

    /// The default build links permissively licensed code only; `MLAudioTTS` adds FluidAudio's copyleft
    /// text-to-speech resources.
    static func licenses(forTraits traits: [String]) -> [String] {
        let copyleft = traits.contains("MLAudioTTS") ? ["CC-BY-SA-4.0", "GPL-3.0-or-later"] : []
        return (["Apache-2.0", "MIT"] + copyleft).sorted()
    }

    /// A step for `cobble doctor` when an installed `cobble-ml` cannot serve this `cobble`.
    public var remediations: [String] {
        guard binaryPath != nil, let commit, !versionMatches else { return [] }
        return [
            "cobble-ml was built from commit \(commit), which differs from cobble. "
                + "Reinstall both with scripts/install-macos.sh."
        ]
    }

    /// Folds a caller-observed `DoctorMLReport` into the Permission Host's `doctor` JSON object, updating `ml`,
    /// `remediations`, and `healthy` so `cobble doctor` and `cobble doctor --direct` agree without waking `cobble-ml`
    /// inside `Cobblesmith.app`.
    package static func merging(
        _ mlReport: DoctorMLReport,
        intoDoctorJSON object: [String: JSONValue]
    ) -> [String: JSONValue] {
        var merged = object
        if let mlData = try? JSONEncoder().encode(mlReport),
           let mlJSON = try? JSONDecoder().decode(JSONValue.self, from: mlData) {
            merged["ml"] = mlJSON
        }
        guard !mlReport.remediations.isEmpty else { return merged }
        var steps: [JSONValue] = []
        if case .array(let existing) = merged["remediations"] {
            steps.append(contentsOf: existing)
        }
        for step in mlReport.remediations where !steps.contains(.string(step)) {
            steps.append(.string(step))
        }
        merged["remediations"] = .array(steps)
        merged["healthy"] = .bool(false)
        return merged
    }
}
