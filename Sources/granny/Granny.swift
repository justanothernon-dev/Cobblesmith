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

    func run() throws {
        let meta = GrannyMeta(
            command: "granny",
            version: GrannyCore.version,
            commit: GrannyCore.buildCommit
        )
        let envelope = GrannyResponseEnvelope<String>(meta: meta, results: [])
        let output = try GrannyJSON.encodeToString(envelope)
        print(output)
    }

    static func main() {
        do {
            var command = try parseAsRoot()
            try command.run()
        } catch let error as GrannyError {
            emitError(error)
            Foundation.exit(error.exitCode.rawValue)
        } catch {
            let parserExitCode = exitCode(for: error)
            if parserExitCode == .success {
                exit(withError: error)
            }
            if parserExitCode == .validationFailure {
                let message = fullMessage(for: error)
                if !message.isEmpty {
                    FileHandle.standardError.write(Data((message + "\n").utf8))
                }
                Foundation.exit(GrannyExitCode.usageError.rawValue)
            }
            let wrapped = GrannyError(
                code: "unexpected_error",
                message: error.localizedDescription,
                exitCode: .genericFailure
            )
            emitError(wrapped)
            Foundation.exit(wrapped.exitCode.rawValue)
        }
    }

    private static func emitError(_ error: GrannyError) {
        if let json = try? GrannyJSON.encodeToString(GrannyErrorEnvelope(error: error)) {
            FileHandle.standardOutput.write(Data((json + "\n").utf8))
        } else {
            FileHandle.standardError.write(Data((error.message + "\n").utf8))
        }
    }
}
