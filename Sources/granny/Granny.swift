import ArgumentParser
import Foundation
import GrannyCore

struct GrannyOptions: ParsableArguments {
    @Flag(
        name: .long,
        help: "Run directly in-process instead of routing through the Permission Host."
    )
    var direct = false
}

protocol GrannyCommand: ParsableCommand {
    static var permissionRequirement: CommandPermissionRequirement { get }
    var options: GrannyOptions { get }
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult
}

extension GrannyCommand {
    static var permissionRequirement: CommandPermissionRequirement { .requiresPermissionHost(.oneShot) }

    func response<Item: Encodable & Sendable>(
        _ results: [Item],
        contactsAccess: ContactsAccessStatus? = nil,
        preservingFalseFor keys: Set<String> = []
    ) throws -> PermissionHostOneShotResult {
        let meta = GrannyMeta(
            command: Self.configuration.commandName ?? "granny",
            version: GrannyCore.version,
            commit: GrannyCore.buildCommit,
            contactsAccess: contactsAccess?.rawValue
        )
        let envelope = GrannyResponseEnvelope(meta: meta, results: results)
        let output = try GrannyJSON.encodeToString(envelope, preservingFalseFor: keys)
        return PermissionHostOneShotResult(exitCode: 0, stdout: Data((output + "\n").utf8), stderr: Data())
    }
}

@main
struct Granny: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "granny",
        abstract: "Agent-first macOS integration CLI for Apple apps and media.",
        version: "\(GrannyCore.version) (\(GrannyCore.buildCommit))",
        subcommands: [Doctor.self, Authorize.self]
    )

    @OptionGroup var options: GrannyOptions

    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    private static let callerTTYArgument = "--_granny-caller-tty"

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        try response([String]())
    }

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let trampolined = PermissionHostTrampolineChild.handleIfTrampolined(arguments: arguments) { stripped, _ in
            // LaunchServices does not forward the caller's terminal descriptors.
            let callerTTY = stripped.last == callerTTYArgument && Bundle.main.bundleURL.pathExtension == "app"
            let commandArguments = callerTTY ? Array(stripped.dropLast()) : stripped
            return dispatch(arguments: commandArguments, isTrampolined: true, callerTTY: callerTTY)
        }
        if let trampolined {
            Foundation.exit(trampolined)
        }
        let result = dispatch(arguments: arguments)
        FileHandle.standardOutput.write(result.stdout)
        FileHandle.standardError.write(result.stderr)
        Foundation.exit(result.exitCode)
    }

    private static func dispatch(
        arguments: [String],
        isTrampolined: Bool = false,
        callerTTY: Bool = false
    ) -> PermissionHostOneShotResult {
        do {
            var parsed = try parseAsRoot(arguments)
            guard let command = parsed as? any GrannyCommand else {
                // ArgumentParser's built-in help command throws a clean exit with the selected help text.
                try parsed.run()
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
            let environment = LiveSystemEnvironment(callerInteractiveTTYOverride: callerTTY ? true : nil)
            let requiresInteractiveTTY = command is Authorize
            if requiresInteractiveTTY {
                try AuthorizeService(environment: environment).requireInteractiveTTY()
            }
            if isTrampolined {
                return try command.rendered(executionMode: .permissionHost, environment: environment)
            }

            let requirement = type(of: command).permissionRequirement
            let config = requirement == .zeroPermission ? GrannyConfig.default : try GrannyConfigLoader.load()
            let request = PermissionHostRequest(
                requirement: requirement,
                directFlag: command.options.direct,
                config: config,
                context: .current(),
                arguments: requiresInteractiveTTY ? arguments + [callerTTYArgument] : arguments
            )
            let executionMode: DoctorExecutionMode = request.context.isRunningInsidePermissionHost
                && !request.directFlag ? .permissionHost : .direct
            return try PermissionHostDispatcher().dispatchOneShot(request: request) {
                try command.rendered(executionMode: executionMode, environment: environment)
            }
        } catch {
            return result(for: error)
        }
    }

    /// Help and version text go to stdout with exit 0, usage errors to stderr with exit 2, and every other
    /// failure becomes an error envelope on stdout.
    private static func result(for error: any Error) -> PermissionHostOneShotResult {
        if error is GrannyError {
            return PermissionHostOneShotResult(error: error)
        }
        let parserExitCode = exitCode(for: error)
        let message = fullMessage(for: error)
        let text = Data((message.isEmpty ? "" : message + "\n").utf8)
        if parserExitCode == .success {
            return PermissionHostOneShotResult(exitCode: GrannyExitCode.success.rawValue, stdout: text, stderr: Data())
        }
        if parserExitCode == .validationFailure {
            return PermissionHostOneShotResult(
                exitCode: GrannyExitCode.usageError.rawValue,
                stdout: Data(),
                stderr: text
            )
        }
        return PermissionHostOneShotResult(error: error)
    }
}
