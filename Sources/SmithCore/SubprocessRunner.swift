import Foundation
import Synchronization

/// Parameters for a deadline-bounded external command execution.
public struct SubprocessInvocation: Sendable, Equatable {
    public let executablePath: String
    public let arguments: [String]
    public let environment: [String: String]?
    public let stdinData: Data?
    public let timeout: Duration

    public init(
        executablePath: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        timeout: Duration = .seconds(10)
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.stdinData = stdinData
        self.timeout = timeout
    }
}

/// Captured standard output, standard error, and exit status from a finished subprocess.
public struct SubprocessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

/// Structured failure from a deadline-bounded subprocess execution.
public enum SubprocessFailure: Error, Sendable, Equatable {
    case timedOut(executablePath: String, timeout: Duration)
    case launchFailed(executablePath: String, message: String)
    case signaled(executablePath: String, signal: Int32)
}

/// Narrow seam for running bounded child processes without blocking indefinitely.
public protocol SubprocessRunner: Sendable {
    func run(_ invocation: SubprocessInvocation) async throws -> SubprocessResult
}

public extension SubprocessRunner {
    /// Blocks the calling thread until `run(_:)` finishes. Call only from threads outside the cooperative pool.
    func runSynchronously(_ invocation: SubprocessInvocation) throws -> SubprocessResult {
        let outcome = Mutex<Result<SubprocessResult, any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let result: Result<SubprocessResult, any Error>
            do { result = .success(try await run(invocation)) } catch { result = .failure(error) }
            outcome.withLock { $0 = result }
            done.signal()
        }
        done.wait()
        guard let result = outcome.withLock({ $0 }) else { throw CancellationError() }
        return try result.get()
    }
}

/// Shared hook allowing `SmithIdentity` to register a live `PhoneNumberKit` parse probe without coupling `SmithCore`.
public enum PhoneNumberMetadataProbeRegistry {
    private static let storage = Mutex<(@Sendable (Bundle) -> Bool)?>(nil)

    public static var probe: (@Sendable (Bundle) -> Bool)? {
        storage.withLock { $0 }
    }

    public static func register(_ probe: @escaping @Sendable (Bundle) -> Bool) {
        storage.withLock { $0 = probe }
    }
}

/// Shared hook for registering the live `swift-subprocess` adapter outside `SmithCore`.
public enum SubprocessRunnerRegistry {
    private static let storage = Mutex<(any SubprocessRunner)?>(nil)

    public static var defaultRunner: (any SubprocessRunner)? {
        storage.withLock { $0 }
    }

    public static func register(_ runner: any SubprocessRunner) {
        storage.withLock { $0 = runner }
    }
}

public extension PermissionHostClient {
    init(
        paths: PermissionHostPaths = .default(),
        buildCommit: String = SmithCore.buildCommit,
        launchTimeout: Duration,
        subprocessRunner: any SubprocessRunner,
        appBundleURLOverride: URL? = nil
    ) {
        self.init(
            paths: paths,
            buildCommit: buildCommit,
            stopDrainMilliseconds: 15_000,
            spawner: nil,
            launchTimeout: launchTimeout,
            subprocessRunner: subprocessRunner,
            appBundleURLOverride: appBundleURLOverride
        )
    }
}
