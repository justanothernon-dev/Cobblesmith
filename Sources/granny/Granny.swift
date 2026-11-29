import ArgumentParser
import Foundation
import GrannyCore

@main
struct Granny: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "granny",
        abstract: "Agent-first macOS integration CLI for Apple apps and media.",
        version: "\(GrannyCore.version) (\(GrannyCore.buildCommit))",
        subcommands: []
    )

    @Flag(
        name: .long,
        help: "Run directly in-process instead of routing through the Permission Host."
    )
    var direct = false

    /// Root, `--help` and `--version` need no macOS permission, so they never leave the calling process.
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission

    func run() throws {
        FileHandle.standardOutput.write(try rendered().stdout)
    }

    private func rendered() throws -> PermissionHostOneShotResult {
        let meta = GrannyMeta(
            command: "granny",
            version: GrannyCore.version,
            commit: GrannyCore.buildCommit
        )
        let envelope = GrannyResponseEnvelope<String>(meta: meta, results: [])
        let output = try GrannyJSON.encodeToString(envelope)
        return PermissionHostOneShotResult(exitCode: 0, stdout: Data((output + "\n").utf8), stderr: Data())
    }

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let trampolined = PermissionHostTrampolineChild.handleIfTrampolined(arguments: arguments) { stripped, _ in
            runInProcess(arguments: stripped)
        }
        if let trampolined {
            Foundation.exit(trampolined)
        }
        let result = dispatch(arguments: arguments)
        FileHandle.standardOutput.write(result.stdout)
        FileHandle.standardError.write(result.stderr)
        Foundation.exit(result.exitCode)
    }

    /// Runs the command here, or in Granny.app when it needs the Permission Host and is not running direct.
    private static func dispatch(arguments: [String]) -> PermissionHostOneShotResult {
        do {
            let command = try parse(arguments)
            let config = permissionRequirement == .zeroPermission ? GrannyConfig.default : try GrannyConfigLoader.load()
            let request = PermissionHostRequest(
                requirement: permissionRequirement,
                directFlag: command.direct,
                config: config,
                context: .current(),
                arguments: arguments
            )
            return try PermissionHostDispatcher().dispatchOneShot(request: request) {
                try command.rendered()
            }
        } catch {
            return result(for: error)
        }
    }

    private static func runInProcess(arguments: [String]) -> PermissionHostOneShotResult {
        do {
            return try parse(arguments).rendered()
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
