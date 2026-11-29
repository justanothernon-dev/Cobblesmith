import Foundation
import GrannyCore

/// Coordinates decoding, engine execution, and compact JSON result shaping for local audio files.
public struct TranscriptionService: Sendable {
    public let engine: any TranscriptionEngine
    public let temporaryRoot: URL

    public init(
        engine: any TranscriptionEngine,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) {
        self.engine = engine
        self.temporaryRoot = temporaryRoot
    }

    public func transcribeFile(
        at url: URL,
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionResultItem {
        let configuration = EngineConfiguration(offline: options.offline, diarize: options.diarize)
        return try await MediaAudioDecoder.withStagedPCM(from: url, temporaryRoot: temporaryRoot) { staged in
            try await engine.prepare(configuration: configuration)
            try Task.checkCancellation()
            let output = try await engine.transcribe(
                stagedPCMURL: staged.url,
                duration: staged.duration,
                configuration: configuration
            )
            return TranscriptionResultItem(
                file: url.path,
                text: output.text,
                duration: output.duration,
                characters: output.text.count,
                segments: output.segments,
                words: options.includeWords ? output.words : nil
            )
        }
    }

    public func transcribeBatch(
        urls: [URL],
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionBatchResult {
        _ = (urls, options)
        throw GrannyError(
            code: "not_implemented",
            message: "TranscriptionService.transcribeBatch is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
