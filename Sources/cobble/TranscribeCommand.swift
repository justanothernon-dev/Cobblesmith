import ArgumentParser
import Foundation
import SmithCore
import CobbleTranscription

struct Transcribe: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files, or a Voice Memo, on-device."
    )
    static let defaultView: OutputView = .summary

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String] = []

    @Option(help: "Resolve and transcribe a Voice Memo by ID or title query.")
    var memo: String?

    @Flag(help: "Include word-level timestamps.")
    var words = false

    @Option(help: "On-device transcription engine.")
    var engine: TranscriptionEngineKind = .fluid

    @Flag(help: "Use installed speech assets or cached models and disable downloads.")
    var offline = false

    @Flag(help: "Attach anonymous speaker labels using Nemotron 3 diarization (fluid only).")
    var diarize = false

    @Flag(help: "Keep long transcripts inline on stdout instead of spilling them to the cache.")
    var inline = false

    @Option(help: "Export format: json, txt, srt, vtt, or all. Requires --out or --out-dir.")
    var format: TranscriptExportFormat?

    @Option(help: "Export path for a single input file.")
    var out: String?

    @Option(help: "Export directory for one or more input files.")
    var outDir: String?

    @OptionGroup var viewOptions: CobbleViewOptions
    @OptionGroup var options: CobbleOptions
    /// Reading Voice Memos needs the Permission Host's grants; local files and early usage errors stay local.
    var route: CommandRoute {
        .host(rendered).runningLocally(when: memo == nil || !engine.supports(diarize: diarize))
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
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        try engine.validate(configuration: .init(offline: offline, diarize: diarize))
        let service = TranscriptionService(engine: engine.makeEngine())
        let transcriptionOptions = TranscriptionOptions(
            includeWords: words,
            offline: offline,
            diarize: diarize,
            inline: inline,
            format: format,
            outPath: out.map { WarmHostInvocation.resolvePath($0, host: host) },
            outDir: outDir.map { WarmHostInvocation.resolvePath($0, host: host) },
            view: viewOptions.view ?? Self.defaultView
        )
        if let memo {
            let item = try await service.transcribeMemo(
                matching: memo, store: LiveTSRPVoiceMemosStore(), options: transcriptionOptions
            )
            return try renderPage(SmithPage(results: [item]))
        }
        let batch = try await service.transcribeBatch(
            urls: files.map { URL(fileURLWithPath: $0) },
            options: transcriptionOptions
        )
        return try renderPage(SmithPage(results: batch.items, hasBatchPartialFailure: batch.partialFailure))
    }
}

extension TranscriptionEngineKind: ExpressibleByArgument {}
extension TranscriptExportFormat: ExpressibleByArgument {}
