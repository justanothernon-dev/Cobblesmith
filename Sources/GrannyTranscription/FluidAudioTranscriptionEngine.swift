import FluidAudio
import Foundation
import GrannyCore

/// Loads Parakeet Ultra and optional Nemotron 3 on demand and reuses them for subsequent files.
public actor FluidAudioTranscriptionEngine: TranscriptionEngine {
    private static let loader = ModelLoader()
    private var managerTask: Task<AsrManager, Error>?
    private var diarizerTask: Task<OfflineDiarizer, Error>?

    public init() {}

    public func prepare(configuration: EngineConfiguration) async throws {
        _ = try await manager(configuration: configuration)
        if configuration.diarize {
            _ = try await diarizer(offline: configuration.offline)
        }
    }

    public func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        let manager = try await manager(configuration: configuration)
        try Task.checkCancellation()
        let result: ASRResult
        do {
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            result = try await manager.transcribe(stagedPCMURL, decoderState: &decoderState)
            try Task.checkCancellation()
        } catch {
            try Task.checkCancellation()
            throw GrannyError(
                code: "transcription_failed",
                message: "Parakeet Ultra transcription failed: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let words = buildWordTimings(from: result.tokenTimings ?? []).map {
            TranscriptWord(word: $0.word, start: $0.startTime, end: $0.endTime)
        }
        if configuration.diarize {
            let diarizer = try await diarizer(offline: configuration.offline)
            let aligned = try await diarizer.align(words: words, from: stagedPCMURL, duration: duration)
            return RawTranscriptionOutput(
                text: result.text, duration: duration, words: aligned.words, segments: aligned.segments
            )
        }
        return RawTranscriptionOutput(
            text: result.text, duration: duration, words: words,
            segments: Self.segments(text: result.text, duration: duration, words: words)
        )
    }

    private func manager(configuration: EngineConfiguration) async throws -> AsrManager {
        try Task.checkCancellation()
        if let managerTask {
            return try await managerTask.value
        }
        let task = Task {
            try await Self.loader.load(offline: configuration.offline, modelName: "Parakeet Ultra") {
                let models = try await AsrModels.downloadAndLoad(version: .ultra)
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                return manager
            }
        }
        managerTask = task
        do {
            return try await task.value
        } catch {
            managerTask = nil
            throw error
        }
    }

    private func diarizer(offline: Bool) async throws -> OfflineDiarizer {
        try Task.checkCancellation()
        if let diarizerTask {
            let result = await diarizerTask.result
            try Task.checkCancellation()
            return try result.get()
        }
        let task = Task {
            try await Self.loader.load(offline: offline, modelName: "Nemotron 3") {
                try await OfflineDiarizer.load()
            }
        }
        diarizerTask = task
        let result = await task.result
        if case .failure = result {
            diarizerTask = nil
        }
        try Task.checkCancellation()
        return try result.get()
    }

    static func segments(text: String, duration: Double, words: [TranscriptWord]) -> [TranscriptSegment] {
        guard !words.isEmpty else {
            return text.isEmpty ? [] : [TranscriptSegment(start: 0, end: duration, text: text)]
        }

        return TranscriptSegment.group(words: words)
    }
}

/// Nemotron's model buffers and diarizer state are used by one inference at a time.
private actor OfflineDiarizer {
    private let diarizer: Nemotron3Diarizer

    private init(models: sending Nemotron3Models) {
        diarizer = Nemotron3Diarizer(config: .offline, models: models)
    }

    static func load() async throws -> OfflineDiarizer {
        try Task.checkCancellation()
        let models = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
        try Task.checkCancellation()
        return OfflineDiarizer(models: models)
    }

    func align(words: [TranscriptWord], from url: URL, duration: Double) throws -> AlignedSpeakerTranscript {
        try Task.checkCancellation()
        do {
            let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(url)
            try Task.checkCancellation()
            let (probabilities, frameCount) = try diarizer.processComplete(samples)
            try Task.checkCancellation()
            return SpeakerAligner.align(
                words: words, probabilities10ms: probabilities, frameCount: frameCount,
                numSpeakers: diarizer.config.numSpeakers, duration: duration
            )
        } catch {
            try Task.checkCancellation()
            throw GrannyError(
                code: "diarization_failed",
                message: "Nemotron 3 diarization failed: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }
}

/// Serializes model loads across engines because FluidAudio's offline flag is process-wide.
private actor ModelLoader {
    private var previous: Task<Void, Never>?

    func load<Model: Sendable>(
        offline: Bool, modelName: String, operation: @Sendable @escaping () async throws -> Model
    ) async throws -> Model {
        let priorLoad = previous
        let load = Task {
            await priorLoad?.value
            let previousMode = ModelHub.offlineMode
            ModelHub.offlineMode = offline
            defer { ModelHub.offlineMode = previousMode }

            do {
                return try await operation()
            } catch {
                try Task.checkCancellation()
                throw Self.modelError(error, offline: offline, modelName: modelName)
            }
        }
        previous = Task { _ = await load.result }
        return try await load.value
    }

    private static func modelError(_ error: any Error, offline: Bool, modelName: String) -> GrannyError {
        if isOfflineCacheMiss(error, offline: offline) {
            return GrannyError(
                code: "offline_model_unavailable",
                message: "\(modelName) models are missing from the local cache and network downloads are disabled.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run granny transcribe online without --offline to populate the model cache."
            )
        }
        return GrannyError(
            code: "model_load_failed",
            message: "Could not load \(modelName): \(error.localizedDescription)",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private static func isOfflineCacheMiss(_ error: any Error, offline: Bool) -> Bool {
        switch error {
        case DownloadError.networkDisabled, DownloadError.modelMissing:
            return true
        case AsrModelsError.modelNotFound:
            return offline
        case DownloadError.downloadFailed(_, let underlying):
            return isOfflineCacheMiss(underlying, offline: offline)
        default:
            return false
        }
    }
}
