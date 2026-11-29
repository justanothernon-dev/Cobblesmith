import ArgumentParser
import Foundation
import GrannyCore
import GrannyTranscription

struct Transcribe: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files, or a Voice Memo, on-device."
    )

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String] = []

    @Option(help: "Resolve and transcribe a Voice Memo by ID or title query.")
    var memo: String?

    @Flag(help: "Include word-level timestamps.")
    var words = false

    @Flag(help: "Use cached models and disable network downloads.")
    var offline = false

    @Flag(help: "Attach anonymous speaker labels using Nemotron 3 diarization.")
    var diarize = false

    @Flag(help: "Keep long transcripts inline on stdout instead of spilling them to the cache.")
    var inline = false

    @Option(help: "Export format: json, txt, srt, vtt, or all. Requires --out or --out-dir.")
    var format: TranscriptExportFormat?

    @Option(help: "Export path for a single input file.")
    var out: String?

    @Option(help: "Export directory for one or more input files.")
    var outDir: String?

    @OptionGroup var options: GrannyOptions

    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission

    /// Reading Voice Memos needs the Permission Host's grants; local files stay zero-permission.
    var permissionRequirement: CommandPermissionRequirement {
        memo == nil ? .zeroPermission : .requiresPermissionHost(.oneShot)
    }

    // LaunchServices can start Granny.app in a different working directory.
    var argumentsForPermissionHost: [String]? {
        guard let memo else { return nil }
        var arguments = ["transcribe", "--memo=\(memo)"]
        let flags = [("--words", words), ("--offline", offline), ("--diarize", diarize), ("--inline", inline)]
        arguments += flags.filter(\.1).map(\.0)
        if let format { arguments.append("--format=\(format.rawValue)") }
        if let out { arguments.append("--out=\(Self.absolutePath(out))") }
        if let outDir { arguments.append("--out-dir=\(Self.absolutePath(outDir))") }
        return arguments
    }

    private static func absolutePath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    func validate() throws {
        if memo != nil, !files.isEmpty {
            throw ValidationError("Pass either --memo or input files, not both.")
        }
        if memo == nil, files.isEmpty {
            throw ValidationError("Pass one or more input files, or --memo <id-or-title>.")
        }
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        let service = TranscriptionService(engine: FluidAudioTranscriptionEngine())
        let transcriptionOptions = TranscriptionOptions(
            includeWords: words,
            offline: offline,
            diarize: diarize,
            inline: inline,
            format: format,
            outPath: out,
            outDir: outDir
        )
        let emptyKeys: Set<String> = words ? ["text", "segments", "words"] : ["text", "segments"]
        if let memo {
            let item = try await service.transcribeMemo(
                matching: memo, store: LiveTSRPVoiceMemosStore(), options: transcriptionOptions
            )
            return try response([item], preservingEmptyFor: emptyKeys)
        }
        let batch = try await service.transcribeBatch(
            urls: files.map { URL(fileURLWithPath: $0) },
            options: transcriptionOptions
        )
        return try response(batch.items, partialFailure: batch.partialFailure, preservingEmptyFor: emptyKeys)
    }
}

extension TranscriptExportFormat: ExpressibleByArgument {}
