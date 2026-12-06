import ArgumentParser
import Foundation
import SmithCore
import SmithIdentity

extension OutputView: ExpressibleByArgument {}

struct CobbleOptions: ParsableArguments {
    @Flag(
        inversion: .prefixedNo,
        help: "Run directly in-process instead of routing through the Permission Host."
    )
    var direct: Bool?
}

struct CobbleViewOptions: ParsableArguments {
    @Option(help: "Output detail view (summary or full).")
    var view: OutputView?
}

/// Every `cobble` subcommand: its flags plus the one route that says how it reaches its domain.
protocol CobbleCommand: ParsableCommand {
    var options: CobbleOptions { get }
    var route: CommandRoute { get }
}

/// Implemented by long-running streaming subcommands such as `cobble messages watch`.
protocol CobbleStreamingCommand: CobbleCommand {
    func runStreaming(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        emit: @escaping @Sendable (String) -> Void
    ) throws -> Int32
}

/// One request inside the Permission Host: the caller's context plus the warm services the host keeps alive.
struct WarmHostInvocation: Sendable {
    let context: PermissionHostRequestContext
    /// The host-level contact cache every domain shares.
    let contactResolver: ContactResolver
    let domainServices: [String: any Sendable]

    /// The warm service a registered domain built through `DomainDescriptor.makeWarmService`.
    func service<T>(_ type: T.Type = T.self, of descriptor: DomainDescriptor) -> T? {
        domainServices[descriptor.id] as? T
    }

    static func resolvePath(_ path: String, host: Self?) -> String {
        let cwd = host?.context.callerCwd ?? FileManager.default.currentDirectoryPath
        let absolute = SmithPaths.resolvePath(path, relativeTo: cwd)
        return URL(fileURLWithPath: absolute).standardizedFileURL.path
    }
}

/// What a caller-side hand-off works with: the invocation as typed, its config, and the send to the host.
struct CallerHandoff {
    let arguments: [String]
    let config: SmithConfig
    let callerCwd: String
    let send: (_ arguments: [String], _ lane: PermissionHostWireRequest.Lane) async throws
        -> PermissionHostOneShotResult
}

/// How one command reaches its domain: where it may run, the Scope rung and Write Lane it needs, and its body.
/// The body receives the host invocation inside the Permission Host and `nil` in the caller's own process.
struct CommandRoute {
    typealias Lane = PermissionHostWireRequest.Lane
    typealias Body = (DoctorExecutionMode, any SystemEnvironment, WarmHostInvocation?) async throws
        -> PermissionHostOneShotResult

    var requirement: CommandPermissionRequirement = .requiresPermissionHost(.oneShot)
    /// The rung on the domain's capability ladder; `nil` derives `r` or `rw` from the lane.
    var scopeLevel: String?
    /// The lane this run takes, given the config that supplies its defaults.
    var lane: (SmithConfig) -> Lane = { _ in .concurrent }
    /// The account an account-scoped domain is asked for, when the command resolves one itself.
    var scopeAccount: String?
    var allowsAccountScopedEnumeration = false
    /// Replaces the plain forward to the Permission Host when the caller must validate first or recover a
    /// lost receipt. Such a command renders its own failures, so the host reports them unrendered.
    var callerHandoff: ((CallerHandoff) async throws -> PermissionHostOneShotResult)?
    var body: Body

    /// Whether the Permission Host runs this command when the caller does not run it in-process.
    var isHostServed: Bool { requirement != .zeroPermission || callerHandoff != nil }

    /// Served by the Permission Host; runs in the caller's process only under `--direct`.
    static func host(_ body: @escaping Body) -> CommandRoute {
        CommandRoute(body: body)
    }

    /// Runs in the caller's own process and never reaches the Permission Host.
    static func local(
        _ body: @escaping (DoctorExecutionMode, any SystemEnvironment) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        CommandRoute(requirement: .zeroPermission) { mode, environment, _ in try await body(mode, environment) }
    }

    /// A domain write: a dry run stays concurrent, a real write queues on the domain's Write Lane.
    static func write(to descriptor: DomainDescriptor, dryRun: Bool, _ body: @escaping Body) -> CommandRoute {
        CommandRoute(scopeLevel: "rw", lane: { _ in dryRun ? .concurrent : .writeLane(of: descriptor) }, body: body)
    }

    /// Keeps the command in the caller's process when it can answer without the host's grants.
    func runningLocally(when local: Bool) -> CommandRoute {
        guard local else { return self }
        var copy = self
        copy.requirement = .zeroPermission
        return copy
    }
}

extension CobbleCommand {
    func renderPage<Extras: SmithDomainOutcomeExtras, Item: Encodable & Sendable>(
        _ page: SmithPage<Extras, Item>
    ) throws -> PermissionHostOneShotResult {
        try SmithRenderer.renderList(page)
    }

    func renderSingleton<Value: Encodable & Sendable>(
        _ value: Value,
        exitCode: SmithExitCode = .success
    ) throws -> PermissionHostOneShotResult {
        try SmithRenderer.renderSingleton(value, exitCode: exitCode)
    }

    func render<Meta, Item>(
        meta: Meta, results: [Item], exitCode: SmithExitCode
    ) throws -> PermissionHostOneShotResult where Meta: Encodable & Sendable, Item: Encodable & Sendable {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results), full: false)
        return PermissionHostOneShotResult(
            exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data()
        )
    }

    func response<Item: Encodable & Sendable>(
        _ results: [Item],
        commandName: String? = nil,
        contactsAccess: ContactsAccessStatus? = nil,
        partialFailure: Bool = false
    ) throws -> PermissionHostOneShotResult {
        let meta = SmithMeta(
            command: commandName ?? Self.configuration.commandName ?? "cobble",
            version: SmithCore.version,
            commit: SmithCore.buildCommit,
            contactsAccess: contactsAccess?.rawValue,
            partialFailure: partialFailure
        )
        let envelope = SmithResponseEnvelope(meta: meta, results: results)
        let output = try SmithJSON.encodeToString(envelope, full: false)
        let exitCode = partialFailure ? SmithExitCode.genericFailure.rawValue : SmithExitCode.success.rawValue
        return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data((output + "\n").utf8), stderr: Data())
    }
}

extension CobbleStreamingCommand {
    /// Streams from the Permission Host; in the caller's own process it writes each line to stdout.
    var route: CommandRoute {
        CommandRoute(requirement: .requiresPermissionHost(.streaming)) { mode, environment, _ in
            let code = try runStreaming(executionMode: mode, environment: environment) { line in
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
            }
            return PermissionHostOneShotResult(exitCode: code, stdout: Data(), stderr: Data())
        }
    }
}
