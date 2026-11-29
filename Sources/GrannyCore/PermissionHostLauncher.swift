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
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> PermissionHostContext {
        PermissionHostContext(isRunningInsidePermissionHost: false, installedAppBundleURL: nil)
    }
}

/// Captured output and exit status from a one-shot Permission Host invocation.
public struct PermissionHostOneShotResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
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

/// Live LaunchServices Permission Host launcher (implemented in Permission Host slice).
public struct LivePermissionHostLauncher: PermissionHostLauncher, Sendable {
    public typealias HostProcessSpawner = @Sendable (URL, [String]) throws -> Process

    public init(spawner: HostProcessSpawner? = nil) {}

    public func runOneShot(
        appBundleURL: URL,
        arguments: [String]
    ) throws -> PermissionHostOneShotResult {
        throw GrannyError(code: "unimplemented", message: "LivePermissionHostLauncher unimplemented")
    }

    public func runStreaming(
        appBundleURL: URL,
        arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)? = nil
    ) throws -> Int32 {
        throw GrannyError(code: "unimplemented", message: "LivePermissionHostLauncher unimplemented")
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
}

/// Routes commands either directly in-process or through PermissionHostLauncher.
public struct PermissionHostDispatcher: Sendable {
    public init(launcher: any PermissionHostLauncher = LivePermissionHostLauncher()) {}

    public func dispatchOneShot(
        request: PermissionHostRequest,
        inProcess: () throws -> PermissionHostOneShotResult
    ) throws -> PermissionHostOneShotResult {
        throw GrannyError(code: "unimplemented", message: "PermissionHostDispatcher unimplemented")
    }

    public func dispatchStreaming(
        request: PermissionHostRequest,
        onLine: @escaping @Sendable (String) -> Void,
        shouldTerminate: (@Sendable () -> Bool)? = nil,
        inProcess: (@escaping @Sendable (String) -> Void) throws -> Int32
    ) throws -> Int32 {
        throw GrannyError(code: "unimplemented", message: "PermissionHostDispatcher unimplemented")
    }
}

/// Executes the child side of a trampolined invocation inside Granny.app when trampoline args are present.
public enum PermissionHostTrampolineChild {
    public static func handleIfTrampolined(
        arguments: [String],
        execute: ([String], @escaping @Sendable (String) -> Void) throws -> PermissionHostOneShotResult
    ) -> Int32? {
        nil
    }
}
