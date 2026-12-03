import Foundation

/// Declares whether a CLI command requires the signed Cobblesmith.app Permission Host.
public enum CommandPermissionRequirement: Sendable, Equatable {
    case zeroPermission
    case requiresPermissionHost(PermissionHostExecutionMode)
}

/// Execution mode for Permission Host delegation.
public enum PermissionHostExecutionMode: Sendable, Equatable {
    case oneShot
    case streaming
}

/// Runtime context inspected when deciding whether the process is already running inside Cobblesmith.app.
public struct PermissionHostContext: Sendable, Equatable {
    public let isRunningInsidePermissionHost: Bool
    public let installedAppBundleURL: URL?

    public init(
        isRunningInsidePermissionHost: Bool,
        installedAppBundleURL: URL?
    ) {
        self.isRunningInsidePermissionHost = isRunningInsidePermissionHost
        self.installedAppBundleURL = installedAppBundleURL
    }

    public static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = CommandLine.arguments,
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectoryURL: URL? = nil
    ) -> PermissionHostContext {
        let resolvedHome = homeDirectoryURL ?? SmithPaths.homeDirectoryURL(environment: environment)
        let isInside = bundleURL.pathExtension == "app"
            || arguments.first?.contains(".app/Contents/MacOS/") == true
            || environment["COBBLE_IN_PERMISSION_HOST"] == "1"
        return PermissionHostContext(
            isRunningInsidePermissionHost: isInside,
            installedAppBundleURL: installedAppBundleURL(
                environment: environment,
                homeDirectoryURL: resolvedHome
            )
        )
    }

    /// Returns the first existing candidate, or the per-user location so callers can report it as missing.
    private static func installedAppBundleURL(
        environment: [String: String],
        homeDirectoryURL: URL
    ) -> URL {
        if let override = environment["COBBLE_APP_BUNDLE"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let userApp = homeDirectoryURL
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Cobblesmith.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Cobblesmith.app", isDirectory: true)
        let installed = [userApp, systemApp].first { FileManager.default.fileExists(atPath: $0.path) }
        return installed ?? userApp
    }
}

/// Captured output and exit status from a one-shot Permission Host invocation.
public struct PermissionHostOneShotResult: Codable, Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data = Data(), stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    /// Renders a failure the way the CLI reports it: an error envelope line on stdout plus its exit code.
    public init(error: any Error, full: Bool = false) {
        let structured = (error as? SmithError) ?? SmithError(
            code: "unexpected_error",
            message: error.localizedDescription,
            exitCode: .genericFailure
        )
        let encoded: String?
        if structured.exitCode == .runtimeOrUncertainFailure {
            encoded = try? SmithJSON.encodeToString(UncertainErrorEnvelope(error: structured.payload), full: full)
        } else {
            encoded = try? SmithJSON.encodeToString(SmithErrorEnvelope(error: structured), full: full)
        }
        if let json = encoded {
            self.init(exitCode: structured.exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data())
        } else {
            self.init(
                exitCode: structured.exitCode.rawValue,
                stdout: Data(),
                stderr: Data((structured.message + "\n").utf8)
            )
        }
    }
}

private struct UncertainErrorEnvelope: Encodable, Sendable, SmithJSONModel {
    static let preservedFalseKeys: Set<String> = ["local", "retrySafe"]
    let error: SmithErrorPayload
}

/// Spawns the unified warm `Cobblesmith.app` Permission Host via LaunchServices when not yet listening.
///
/// Subsequent requests connect over `$HOME/.local/state/cobble/permission-host.sock` via `PermissionHostClient`.
public enum LivePermissionHostLauncher {
    /// Runs `/usr/bin/open -n Cobblesmith.app` through `runner`, bounded by the time left before `deadline`.
    static func spawnWarmHost(
        paths: PermissionHostPaths,
        deadline: ContinuousClock.Instant,
        runner: (any SubprocessRunner)?,
        appBundleURLOverride: URL? = nil
    ) throws {
        let environment = ProcessInfo.processInfo.environment
        let home = paths.homeURL ?? SmithPaths.homeDirectoryURL(environment: environment)
        let bundle = appBundleURLOverride ?? PermissionHostContext.current(
            environment: environment,
            homeDirectoryURL: home
        ).installedAppBundleURL
        guard let bundle, FileManager.default.fileExists(atPath: bundle.path) else {
            let expected = bundle?.path ?? "~/Applications/Cobblesmith.app"
            throw SmithError.permissionHostMissing(expected: expected)
        }
        guard let runner else {
            throw SmithError(code: "permission_host_launch_failed", message: "Could not open Cobblesmith.app.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
        var arguments = ["-n", bundle.path, "--env", "HOME=\(home.path)"]
        if let commit = environment["COBBLE_BUILD_COMMIT"] { arguments += ["--env", "COBBLE_BUILD_COMMIT=\(commit)"] }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw SmithError.permissionHostStartTimeout }
        let invocation = SubprocessInvocation(
            executablePath: "/usr/bin/open",
            arguments: arguments + ["--args", "serve-host"],
            timeout: remaining
        )
        let result: SubprocessResult
        do {
            result = try runner.runSynchronously(invocation)
        } catch SubprocessFailure.timedOut {
            throw SmithError.permissionHostStartTimeout
        } catch {
            throw SmithError(code: "permission_host_launch_failed", message: "Could not open Cobblesmith.app.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
        guard result.exitCode == 0 else {
            throw SmithError(code: "permission_host_launch_failed", message: "Could not open Cobblesmith.app.",
                             exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
    }

}

extension SmithError {
    static var permissionHostStartTimeout: SmithError {
        SmithError(code: "permission_host_start_timeout", message: "The Permission Host did not start.",
                   exitCode: .permissionOrGuardBlocked, retrySafe: true)
    }
}
