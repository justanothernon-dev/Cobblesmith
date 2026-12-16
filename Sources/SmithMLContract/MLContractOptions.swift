import ArgumentParser
import Foundation
import SmithCore

extension TranscriptionEngineKind: ExpressibleByArgument {}
extension TranscriptExportFormat: ExpressibleByArgument {}

/// The transcription flags `cobble transcribe` and `cobble-ml transcribe` share, so the two never drift.
public struct TranscribeContractOptions: ParsableArguments {
    @Flag(help: "Include timed segments.")
    public var timestamps = false

    @Flag(help: "Include word-level timestamps.")
    public var words = false

    @Flag(help: "Use installed speech assets or cached models and disable downloads.")
    public var offline = false

    @Flag(help: "Attach anonymous speaker labels using Nemotron 3 diarization (fluid only).")
    public var diarize = false

    @Option(help: "BCP 47 tag of the spoken language, such as en-US (apple only).")
    public var language: String?

    @Flag(help: "Keep long transcripts inline on stdout instead of spilling them to the cache.")
    public var inline = false

    @Option(help: "Export format: json, txt, srt, vtt, or all. Requires --out or --out-dir.")
    public var format: TranscriptExportFormat?

    @Option(help: "Export path for a single input file.")
    public var out: String?

    @Option(help: "Export directory for one or more input files.")
    public var outDir: String?

    public init() {}

    public var engineConfiguration: EngineConfiguration {
        EngineConfiguration(offline: offline, diarize: diarize, language: language)
    }

    /// The options a `TranscriptionService` runs with; `resolvePath` makes export paths absolute.
    public func transcriptionOptions(resolvePath: (String) -> String) -> TranscriptionOptions {
        TranscriptionOptions(
            includeTimestamps: timestamps,
            includeWords: words,
            offline: offline,
            diarize: diarize,
            inline: inline,
            format: format,
            outPath: out.map(resolvePath),
            outDir: outDir.map(resolvePath),
            language: language
        )
    }

    /// These flags as `cobble-ml transcribe` arguments, with export paths made absolute by `resolvePath`.
    public func forwardedArguments(resolvePath: (String) -> String) -> [String] {
        var arguments: [String] = []
        if timestamps { arguments.append("--timestamps") }
        if words { arguments.append("--words") }
        if offline { arguments.append("--offline") }
        if diarize { arguments.append("--diarize") }
        if let language { arguments += ["--language", language] }
        if inline { arguments.append("--inline") }
        if let format { arguments += ["--format", format.rawValue] }
        if let out { arguments += ["--out", resolvePath(out)] }
        if let outDir { arguments += ["--out-dir", resolvePath(outDir)] }
        return arguments
    }
}

public extension ParsableCommand {
    /// Help and version text go to stdout with exit 0; validation and runtime failures become a plain `{error}`
    /// JSON envelope on stdout with their mapped exit code.
    static func renderedFailure(_ error: any Error, usageHint: String) -> PermissionHostOneShotResult {
        if error is SmithError {
            return SmithRenderer.renderError(error)
        }
        let parserExitCode = exitCode(for: error)
        let message = fullMessage(for: error)
        if parserExitCode == .success {
            let text = Data((message.isEmpty ? "" : message + "\n").utf8)
            return PermissionHostOneShotResult(exitCode: SmithExitCode.success.rawValue, stdout: text, stderr: Data())
        }
        if parserExitCode == .validationFailure {
            let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return SmithRenderer.renderError(
                SmithError(
                    code: "usage_error",
                    message: cleaned.isEmpty ? "Invalid command arguments." : cleaned,
                    exitCode: .usageError,
                    hint: usageHint
                )
            )
        }
        return SmithRenderer.renderError(error)
    }
}

/// Shared UTF-8 `--text-file` reader for local ML subcommands (`speak`, `classify`).
public func readUTF8TextFile(atPath path: String) throws -> String {
    guard let contents = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else {
        throw SmithError(
            code: "text_file_unreadable",
            message: "Could not read UTF-8 text from \(path).",
            exitCode: .usageError
        )
    }
    return contents
}
