import Foundation

/// Declares whether a CLI command requires the signed Granny.app Permission Host.
public enum CommandPermissionRequirement: Sendable, Equatable {
    case zeroPermission
    case requiresPermissionHost(PermissionHostExecutionMode)
}

/// Execution mode for Permission Host delegation.
public enum PermissionHostExecutionMode: Sendable, Equatable {
    case oneShot
    case streaming
}

/// Runtime context inspected when deciding whether to trampoline into Granny.app.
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
        let resolvedHome = homeDirectoryURL ?? GrannyPaths.homeDirectoryURL(environment: environment)
        let isInside = bundleURL.pathExtension == "app"
            || arguments.first?.contains(".app/Contents/MacOS/") == true
            || environment["GRANNY_IN_PERMISSION_HOST"] == "1"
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
        if let override = environment["GRANNY_APP_BUNDLE"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let userApp = homeDirectoryURL
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Granny.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Granny.app", isDirectory: true)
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
    public init(error: any Error) {
        let structured = (error as? GrannyError) ?? GrannyError(
            code: "unexpected_error",
            message: error.localizedDescription,
            exitCode: .genericFailure
        )
        let preservedFalse: Set<String> = structured.exitCode == .runtimeOrUncertainFailure
            ? ["local", "retrySafe"]
            : ["local"]
        if let json = try? GrannyJSON.encodeToString(
            GrannyErrorEnvelope(error: structured),
            preservingFalseFor: preservedFalse
        ) {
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

/// Seam abstracting LaunchServices (`open -n -W`) delegation into Granny.app.
public protocol PermissionHostLauncher: Sendable {
    func runOneShot(
        appBundleURL: URL,
        arguments: [String]
    ) throws -> PermissionHostOneShotResult

    func runStreaming(
        appBundleURL: URL,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)?
    ) throws -> Int32
}

/// Live LaunchServices Permission Host launcher.
///
/// The unified warm Permission Host is spawned via `spawnWarmHost(paths:)` and reached over
/// `$HOME/.local/state/granny/permission-host.sock` by `PermissionHostClient`.
public struct LivePermissionHostLauncher: PermissionHostLauncher, Sendable {
    public init() {}

    public func runOneShot(
        appBundleURL: URL,
        arguments: [String]
    ) throws -> PermissionHostOneShotResult {
        throw GrannyError(
            code: "permission_host_unavailable",
            message: "Direct LaunchServices one-shot delegation is no longer used; route through PermissionHostClient.",
            exitCode: .permissionOrGuardBlocked,
            retrySafe: true
        )
    }

    public func runStreaming(
        appBundleURL: URL,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)? = nil
    ) throws -> Int32 {
        throw GrannyError(
            code: "permission_host_unavailable",
            message: "Direct LaunchServices stream delegation is no longer used; route through PermissionHostClient.",
            exitCode: .permissionOrGuardBlocked,
            retrySafe: true
        )
    }
}

/// Parameters describing a CLI command's Permission Host routing context.
public struct PermissionHostRequest: Sendable, Equatable {
    public let requirement: CommandPermissionRequirement
    public let directFlag: Bool
    public let context: PermissionHostContext
    public let arguments: [String]

    public init(
        requirement: CommandPermissionRequirement,
        directFlag: Bool,
        context: PermissionHostContext,
        arguments: [String]
    ) {
        self.requirement = requirement
        self.directFlag = directFlag
        self.context = context
        self.arguments = arguments
    }

    /// Runs direct when either the `--direct` flag or the config's `direct` setting asks for it.
    public init(
        requirement: CommandPermissionRequirement,
        directFlag: Bool,
        config: GrannyConfig,
        context: PermissionHostContext,
        arguments: [String]
    ) {
        self.init(
            requirement: requirement,
            directFlag: directFlag || config.direct,
            context: context,
            arguments: arguments
        )
    }

    /// Resolves explicit `--direct` / `--no-direct` CLI overrides over `config.json`.
    public init(
        requirement: CommandPermissionRequirement,
        directOverride: Bool?,
        config: GrannyConfig,
        context: PermissionHostContext,
        arguments: [String]
    ) {
        self.init(
            requirement: requirement,
            directFlag: config.applyingOverrides(direct: directOverride).direct,
            context: context,
            arguments: arguments
        )
    }
}

/// Routes commands either directly in-process or through PermissionHostLauncher.
public struct PermissionHostDispatcher: Sendable {
    private let launcher: any PermissionHostLauncher

    public init(launcher: any PermissionHostLauncher = LivePermissionHostLauncher()) {
        self.launcher = launcher
    }

    public func dispatchOneShot(
        request: PermissionHostRequest,
        inProcess: () throws -> PermissionHostOneShotResult
    ) throws -> PermissionHostOneShotResult {
        guard let appBundleURL = try Self.hostBundleURL(for: request) else {
            return try inProcess()
        }
        return try launcher.runOneShot(appBundleURL: appBundleURL, arguments: request.arguments)
    }

    public func dispatchOneShot(
        request: PermissionHostRequest,
        inProcess: () async throws -> PermissionHostOneShotResult
    ) async throws -> PermissionHostOneShotResult {
        guard let appBundleURL = try Self.hostBundleURL(for: request) else {
            return try await inProcess()
        }
        return try launcher.runOneShot(appBundleURL: appBundleURL, arguments: request.arguments)
    }

    public func dispatchStreaming(
        request: PermissionHostRequest,
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)? = nil,
        inProcess: (@escaping @Sendable (String) -> Void) throws -> Int32
    ) throws -> Int32 {
        guard let appBundleURL = try Self.hostBundleURL(for: request) else {
            return try inProcess(onLine)
        }
        return try launcher.runStreaming(
            appBundleURL: appBundleURL,
            arguments: request.arguments,
            onLine: onLine,
            shouldTerminate: shouldTerminate
        )
    }

    /// The bundle to trampoline into, or nil when the command runs in-process.
    private static func hostBundleURL(for request: PermissionHostRequest) throws -> URL? {
        guard case .requiresPermissionHost = request.requirement,
              !request.directFlag,
              !request.context.isRunningInsidePermissionHost else {
            return nil
        }
        guard let appBundleURL = request.context.installedAppBundleURL,
              FileManager.default.fileExists(atPath: appBundleURL.path) else {
            let expected = request.context.installedAppBundleURL?.path ?? "~/Applications/Granny.app"
            throw GrannyError(
                code: "permission_host_missing",
                message: "The Granny.app Permission Host is not installed at \(expected).",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Build and install Granny.app into ~/Applications or /Applications, set "
                    + "GRANNY_APP_BUNDLE to its location, or pass --direct to run with the caller's own grants.",
                retrySafe: true
            )
        }
        return appBundleURL
    }
}

extension LivePermissionHostLauncher {
    static func spawnWarmHost(paths: PermissionHostPaths) throws {
        let environment = ProcessInfo.processInfo.environment
        let home = paths.homeURL ?? GrannyPaths.homeDirectoryURL(environment: environment)
        guard let bundle = PermissionHostContext.current(environment: environment,
                                                         homeDirectoryURL: home).installedAppBundleURL,
              FileManager.default.fileExists(atPath: bundle.path) else {
            throw GrannyError(code: "permission_host_missing", message: "Install Granny.app first.",
                              exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var arguments = ["-n", bundle.path, "--env", "HOME=\(home.path)"]
        if let commit = environment["GRANNY_BUILD_COMMIT"] { arguments += ["--env", "GRANNY_BUILD_COMMIT=\(commit)"] }
        process.arguments = arguments + ["--args", "serve-host"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GrannyError(code: "permission_host_launch_failed", message: "Could not open Granny.app.",
                              exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
    }
}
