import ArgumentParser
import CobbleMLRuntime
import Foundation
import os
import SmithCore
import SmithMLContract

extension OutputView: ExpressibleByArgument {}

/// Transcribes files `cobble` hands over with Parakeet Ultra and optional Nemotron 3 diarization.
struct TranscribeML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe local audio and video files with Parakeet Ultra."
    )

    @Argument(help: "Local WAV, M4A, QTA, CAF, MP4, or MOV files.")
    var files: [String] = []

    @OptionGroup var contract: TranscribeContractOptions

    @Option(help: "Output detail view (summary or full).")
    var view: OutputView = .summary

    @Option(help: .hidden)
    var memoId: String?

    @Option(help: .hidden)
    var voicemailId: String?

    @Option(help: .hidden)
    var memoTitle: String?

    /// Directories exports must stay out of, such as the Voice Memos library a staged file came from.
    @Option(help: .hidden)
    var protectedRoot: [String] = []

    func validate() throws {
        guard !files.isEmpty else {
            throw ValidationError("Pass one or more input files.")
        }
        guard contract.language == nil else {
            throw ValidationError("--language is only supported by cobble transcribe --engine apple.")
        }
        if memoId != nil || voicemailId != nil || memoTitle != nil, files.count != 1 {
            throw ValidationError("A staged recording is transcribed one file at a time.")
        }
    }

    func rendered() async throws -> PermissionHostOneShotResult {
        let logger = CobbleMLRuntime.logger("transcribe")
        let signposter = CobbleMLRuntime.signposter("transcribe")
        let interval = signposter.beginInterval("transcribe")
        defer { signposter.endInterval("transcribe", interval) }
        logger.info(
            "Transcribing \(files.count, privacy: .public) file(s), diarize \(contract.diarize, privacy: .public)"
        )

        let cwd = FileManager.default.currentDirectoryPath
        let options = contract.transcriptionOptions(view: view) { path in
            URL(fileURLWithPath: SmithPaths.resolvePath(path, relativeTo: cwd)).standardizedFileURL.path
        }
        let service = TranscriptionService(engine: FluidAudioTranscriptionEngine())
        if memoId != nil || voicemailId != nil || memoTitle != nil, let file = files.first {
            let item = try await service.transcribeResolvedAudio(
                at: URL(fileURLWithPath: file),
                source: TranscriptionSourceLabel(memoId: memoId, voicemailId: voicemailId, title: memoTitle),
                options: options,
                protectedRoots: protectedRoot.map { URL(fileURLWithPath: $0, isDirectory: true) }
            )
            return try SmithRenderer.renderList(SmithPage(results: [item]))
        }
        let batch = try await service.transcribeBatch(
            urls: files.map { URL(fileURLWithPath: $0) },
            options: options
        )
        return try SmithRenderer.renderList(
            SmithPage(results: batch.items, hasBatchPartialFailure: batch.partialFailure)
        )
    }
}
