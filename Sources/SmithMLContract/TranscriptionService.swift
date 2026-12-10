import Foundation
import SmithCore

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
        let batch = try await transcribeBatch(urls: [url], options: options)
        guard let first = batch.items.first else {
            throw SmithError(
                code: "transcription_failed",
                message: "No transcript result was produced for \(url.path).",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return first
    }

    /// Transcribes inputs in order, preparing the engine at most once. With several inputs, per-file failures
    /// are recorded inline and flagged as a partial failure; a single input's failure, a model-load failure,
    /// or invalid export flags are thrown.
    public func transcribeBatch(
        urls: [URL],
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionBatchResult {
        let plan = try TranscriptExporter.plan(inputs: urls, options: options)
        let configuration = EngineConfiguration(
            offline: options.offline, diarize: options.diarize, language: options.language
        )
        let preparation = EnginePreparation(engine: engine, configuration: configuration)
        var items: [TranscriptionResultItem] = []
        var partialFailure = false
        for (index, url) in urls.enumerated() {
            do {
                items.append(try await batchItem(
                    url: url, options: options, targets: plan?[index], preparation: preparation
                ))
            } catch let failure as EnginePreparationFailure {
                throw failure.underlying
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard urls.count > 1 else { throw error }
                let payload = (error as? SmithError)?.payload ?? SmithErrorPayload(
                    code: "transcription_failed", message: error.localizedDescription
                )
                items.append(TranscriptionResultItem(file: url.path, error: payload))
                partialFailure = true
            }
        }
        return TranscriptionBatchResult(items: items, partialFailure: partialFailure)
    }

    /// Transcribes one audio file the caller already resolved, labelling the result with the recording it
    /// came from, with the same flag, spill, and export behavior as a local file.
    public func transcribeResolvedAudio(
        at audioURL: URL,
        source: TranscriptionSourceLabel,
        options: TranscriptionOptions = .init(),
        protectedRoots: [URL] = []
    ) async throws -> TranscriptionResultItem {
        let targets = try TranscriptExporter.plan(
            inputs: [audioURL], options: options, protectedRoots: protectedRoots
        )?.first
        let configuration = EngineConfiguration(
            offline: options.offline, diarize: options.diarize, language: options.language
        )
        let preparation = EnginePreparation(engine: engine, configuration: configuration)
        do {
            return try await batchItem(
                url: audioURL,
                source: source,
                options: options,
                targets: targets,
                protectedRoots: protectedRoots,
                preparation: preparation
            )
        } catch let failure as EnginePreparationFailure {
            throw failure.underlying
        }
    }

    private func batchItem(
        url: URL,
        source: TranscriptionSourceLabel? = nil,
        options: TranscriptionOptions,
        targets: [ExportTarget]?,
        protectedRoots: [URL] = [],
        preparation: EnginePreparation
    ) async throws -> TranscriptionResultItem {
        let shifted = try await rawOutput(of: url, preparation: preparation)
        let spills = !options.inline && shifted.text.count > options.spillThreshold
        let includesSegments = options.view == .full || targets != nil || spills
        let item = TranscriptionResultItem(
            file: url.path,
            memoId: source?.memoId,
            voicemailId: source?.voicemailId,
            title: source?.title,
            text: shifted.text,
            duration: shifted.duration,
            characters: shifted.text.count,
            segments: includesSegments ? shifted.segments : nil,
            words: options.includeWords ? shifted.words : nil
        )
        if let targets {
            let written = try TranscriptExporter.write(item, to: targets, protectedRoots: protectedRoots)
            return receipt(for: item, saved: written)
        }
        if spills {
            let directory = options.cacheDirectoryURL ?? TranscriptExporter.defaultCacheDirectoryURL()
            let spilled = try TranscriptExporter.spill(
                item, source: url, directory: directory, protectedRoots: protectedRoots
            )
            return receipt(for: item, saved: [spilled.path])
        }
        return item
    }

    /// Decodes one media file and runs the engine on it, with timestamps on the file's own timeline and
    /// nothing exported or spilled.
    public func rawTranscript(
        of url: URL, configuration: EngineConfiguration = .init()
    ) async throws -> RawTranscriptionOutput {
        do {
            return try await rawOutput(
                of: url, preparation: EnginePreparation(engine: engine, configuration: configuration)
            )
        } catch let failure as EnginePreparationFailure {
            throw failure.underlying
        }
    }

    private func rawOutput(of url: URL, preparation: EnginePreparation) async throws -> RawTranscriptionOutput {
        let configuration = preparation.configuration
        if let fileEngine = engine as? any FileTranscriptionEngine {
            if fileEngine is any DirectAssetTranscriptionEngine {
                _ = try await MediaAudioDecoder.inspect(url)
                try await preparation.prepareIfNeeded()
                try Task.checkCancellation()
            }
            return try await fileEngine.transcribe(fileAt: url, configuration: configuration)
        }
        let (output, startOffset) = try await MediaAudioDecoder.withStagedPCM(
            from: url, temporaryRoot: temporaryRoot
        ) { staged in
            try await preparation.prepareIfNeeded()
            try Task.checkCancellation()
            let raw = try await engine.transcribe(
                stagedPCMURL: staged.url,
                duration: staged.duration,
                configuration: configuration
            )
            return (raw, staged.startOffset)
        }
        return Self.applyingStartOffset(startOffset, to: output)
    }

    static func applyingStartOffset(_ offset: Double, to output: RawTranscriptionOutput) -> RawTranscriptionOutput {
        guard offset > 0 else { return output }
        return RawTranscriptionOutput(
            text: output.text,
            duration: output.duration,
            words: output.words.map {
                TranscriptWord(word: $0.word, start: $0.start + offset, end: $0.end + offset, speaker: $0.speaker)
            },
            segments: output.segments.map {
                TranscriptSegment(
                    start: $0.start + offset, end: $0.end + offset, text: $0.text, speaker: $0.speaker
                )
            }
        )
    }

    private func receipt(for item: TranscriptionResultItem, saved: [String]) -> TranscriptionResultItem {
        TranscriptionResultItem(
            file: item.file,
            memoId: item.memoId,
            voicemailId: item.voicemailId,
            title: item.title,
            duration: item.duration,
            characters: item.characters,
            saved: saved
        )
    }
}

/// Names the recording a staged or resolved audio file came from, so its result carries that identity.
public struct TranscriptionSourceLabel: Sendable, Equatable {
    public let memoId: String?
    public let voicemailId: String?
    public let title: String?

    public init(memoId: String? = nil, voicemailId: String? = nil, title: String? = nil) {
        self.memoId = memoId
        self.voicemailId = voicemailId
        self.title = title
    }
}

/// Loads the engine's models at most once per batch, on the first input that decodes.
private actor EnginePreparation {
    let engine: any TranscriptionEngine
    nonisolated let configuration: EngineConfiguration
    private var prepared = false

    init(engine: any TranscriptionEngine, configuration: EngineConfiguration) {
        self.engine = engine
        self.configuration = configuration
    }

    func prepareIfNeeded() async throws {
        guard !prepared else { return }
        do {
            try await engine.prepare(configuration: configuration)
        } catch {
            throw EnginePreparationFailure(underlying: error)
        }
        prepared = true
    }
}

/// Marks a model-load failure so a batch stops instead of recording it against one file.
private struct EnginePreparationFailure: Error {
    let underlying: any Error
}
