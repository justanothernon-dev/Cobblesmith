import ArgumentParser
import CobbleMLModels
import Foundation
import os
import SmithCore
import SmithMLContract

/// A `cobble-ml` subcommand: it returns the final JSON document and exit code `cobble` forwards verbatim.
protocol MLCommand: ParsableCommand {
    func rendered() async throws -> PermissionHostOneShotResult
}

/// Unified Logging and signposts for `cobble-ml`, so stdout stays JSON and stderr stays quiet on success.
enum MLRuntimeLog {
    static let subsystem = CobbleMLModels.logSubsystem

    static func logger(_ category: String) -> os.Logger {
        os.Logger(subsystem: subsystem, category: category)
    }

    static func signposter(_ category: String) -> OSSignposter {
        OSSignposter(subsystem: subsystem, category: category)
    }
}

@main
struct CobbleML: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: MLRuntimePaths.executableName,
        abstract: "Opt-in local ML runtime for Cobblesmith. cobble runs it; it holds no Apple app access.",
        version: "\(SmithCore.version) (\(SmithCore.buildCommit))",
        subcommands: [
            TranscribeML.self, MLStatus.self, WarmML.self, PruneML.self, EmbedML.self,
            ServeML.self, ScorePhotosML.self, ClassifyML.self, SpeakML.self, EmbedMediaML.self
        ]
    )

    static func main() async {
        let result = await dispatch(arguments: Array(CommandLine.arguments.dropFirst()))
        FileHandle.standardOutput.write(result.stdout)
        FileHandle.standardError.write(result.stderr)
        Foundation.exit(result.exitCode)
    }

    private static func dispatch(arguments: [String]) async -> PermissionHostOneShotResult {
        do {
            var parsed = try parseAsRoot(arguments)
            guard let command = parsed as? any MLCommand else {
                // The root command and ArgumentParser's built-in help throw a clean exit with their text.
                try parsed.run()
                return PermissionHostOneShotResult(exitCode: 0)
            }
            return try await command.rendered()
        } catch {
            return renderedFailure(error, usageHint: "Run cobble-ml --help for available subcommands and flags.")
        }
    }
}
