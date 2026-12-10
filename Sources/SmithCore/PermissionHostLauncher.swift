import AppKit
import Foundation
import Synchronization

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
    /// Optional host-side cleanup executed only if the reply is cancelled or fails to send to the caller.
    public var onDeliveryFailure: (@Sendable () -> Void)?

    enum CodingKeys: String, CodingKey {
        case exitCode, stdout, stderr
    }

    public init(
        exitCode: Int32,
        stdout: Data = Data(),
        stderr: Data = Data(),
        onDeliveryFailure: (@Sendable () -> Void)? = nil
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.onDeliveryFailure = onDeliveryFailure
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.exitCode == rhs.exitCode && lhs.stdout == rhs.stdout && lhs.stderr == rhs.stderr
    }

    /// Renders a failure the way the CLI reports it: an error envelope line on stdout plus its exit code.
    public init(error: any Error) {
        self = SmithRenderer.renderError(error)
    }
}

/// Spawns the unified warm `Cobblesmith.app` Permission Host via LaunchServices when not yet listening.
///
/// Subsequent requests connect over `$HOME/.local/state/cobble/permission-host.sock` via `PermissionHostClient`.
public enum LivePermissionHostLauncher {
    package typealias AppLauncher = @Sendable (
        URL, [String], [String: String], @escaping @Sendable ((any Error)?) -> Void
    ) -> Void

    static let liveAppLauncher: AppLauncher = { bundleURL, arguments, environment, completion in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.arguments = arguments
        configuration.environment = environment
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, error in
            completion(error)
        }
    }

    /// Captures an asynchronous LaunchServices open error while the caller polls the host socket.
    final class LaunchErrorBox: Sendable {
        private let stored = Mutex<(any Error)?>(nil)

        var error: (any Error)? { stored.withLock { $0 } }

        func record(_ failure: any Error) {
            stored.withLock { slot in
                if slot == nil { slot = failure }
            }
        }
    }

    /// Starts `Cobblesmith.app` via `NSWorkspace.openApplication` without waiting for AppKit check-in.
    ///
    /// `cobble serve-host` is a headless Unix-socket server that never runs an `NSApplication` loop,
    /// so LaunchServices can hold `openApplication`'s completion handler until its internal timeout
    /// even after the host is already accepting connections. Returning a `LaunchErrorBox` lets
    /// `PermissionHostClient` connect as soon as the socket binds while still surfacing launch errors.
    static func beginWarmHostLaunch(
        paths: PermissionHostPaths,
        deadline: ContinuousClock.Instant,
        appLauncher: AppLauncher? = nil,
        appBundleURLOverride: URL? = nil
    ) throws -> LaunchErrorBox {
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
        guard ContinuousClock.now.duration(to: deadline) > .zero else {
            throw SmithError.permissionHostStartTimeout
        }

        var launchEnvironment: [String: String] = ["HOME": home.path]
        if let commit = environment["COBBLE_BUILD_COMMIT"] {
            launchEnvironment["COBBLE_BUILD_COMMIT"] = commit
        }
        let errorBox = LaunchErrorBox()
        (appLauncher ?? liveAppLauncher)(bundle, ["serve-host"], launchEnvironment) { error in
            if let error { errorBox.record(error) }
        }
        return errorBox
    }
}

extension SmithError {
    static var permissionHostStartTimeout: SmithError {
        SmithError(code: "permission_host_start_timeout", message: "The Permission Host did not start.",
                   exitCode: .permissionOrGuardBlocked, retrySafe: true)
    }
}
