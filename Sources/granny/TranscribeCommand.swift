import ArgumentParser
import Foundation
import GrannyCore
import GrannyTranscription

struct Transcribe: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files on-device."
    )

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String]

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
        let batch = try await service.transcribeBatch(
            urls: files.map { URL(fileURLWithPath: $0) },
            options: transcriptionOptions
        )
        return try response(batch.items, partialFailure: batch.partialFailure)
    }
}

extension TranscriptExportFormat: ExpressibleByArgument {}
