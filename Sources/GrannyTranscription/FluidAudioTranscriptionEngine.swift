import FluidAudio
import Foundation
import GrannyCore

/// Loads Parakeet Ultra and optional Nemotron 3 on demand and reuses them for subsequent files.
public actor FluidAudioTranscriptionEngine: TranscriptionEngine {
    private static let loader = ModelLoader()
    private var loadedManager: AsrManager?
    private var loadedDiarizer: OfflineDiarizer?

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
        if let loadedManager {
            return loadedManager
        }
        let loaded = try await Self.loader.load(offline: configuration.offline, modelName: "Parakeet Ultra") {
            let models = try await AsrModels.downloadAndLoad(version: .ultra)
            try Task.checkCancellation()
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            return manager
        }
        try Task.checkCancellation()
        loadedManager = loaded
        return loaded
    }

    private func diarizer(offline: Bool) async throws -> OfflineDiarizer {
        try Task.checkCancellation()
        if let loadedDiarizer {
            return loadedDiarizer
        }
        let loaded = try await Self.loader.load(offline: offline, modelName: "Nemotron 3") {
            try await OfflineDiarizer.load()
        }
        try Task.checkCancellation()
        loadedDiarizer = loaded
        return loaded
    }

    static func segments(text: String, duration: Double, words: [TranscriptWord]) -> [TranscriptSegment] {
        guard !words.isEmpty else {
            return text.isEmpty ? [] : [TranscriptSegment(start: 0, end: duration, text: text)]
        }

        return TranscriptSegment.group(words: words)
    }
}

/// Nemotron's model buffers and diarizer state are used by one inference at a time off the cooperative pool.
private actor OfflineDiarizer {
    private static let inferenceQueue = DispatchQueue(
        label: "dev.grannyswift.nemotron3-diarizer",
        qos: .userInitiated
    )

    private let box: DiarizerBox

    private final class DiarizerBox: @unchecked Sendable {
        let diarizer: Nemotron3Diarizer
        init(models: sending Nemotron3Models) {
            diarizer = Nemotron3Diarizer(config: .offline, models: models)
        }
    }

    private init(models: sending Nemotron3Models) {
        box = DiarizerBox(models: models)
    }

    static func load() async throws -> OfflineDiarizer {
        try Task.checkCancellation()
        let models = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
        try Task.checkCancellation()
        return OfflineDiarizer(models: models)
    }

    private struct DiarizerOutput: Sendable {
        let probabilities: [Float]
        let frameCount: Int
        let numSpeakers: Int
    }

    func align(words: [TranscriptWord], from url: URL, duration: Double) async throws -> AlignedSpeakerTranscript {
        try Task.checkCancellation()
        let diarizerBox = box
        do {
            let output: DiarizerOutput = try await withCheckedThrowingContinuation { continuation in
                Self.inferenceQueue.async {
                    do {
                        let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(url)
                        let (probs, frames) = try diarizerBox.diarizer.processComplete(samples)
                        continuation.resume(returning: DiarizerOutput(
                            probabilities: probs,
                            frameCount: frames,
                            numSpeakers: diarizerBox.diarizer.config.numSpeakers
                        ))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            try Task.checkCancellation()
            return SpeakerAligner.align(
                words: words, probabilities10ms: output.probabilities, frameCount: output.frameCount,
                numSpeakers: output.numSpeakers, duration: duration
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

/// Serializes model loads across engines because FluidAudio's offline flag is process-wide, while respecting
/// caller cancellation immediately so staged temp directories can unwind without waiting for a cold download.
private actor ModelLoader {
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    func load<Model: Sendable>(
        offline: Bool, modelName: String, operation: @Sendable @escaping () async throws -> Model
    ) async throws -> Model {
        try await acquireTurn()
        defer { releaseTurn() }

        let previousMode = ModelHub.offlineMode
        ModelHub.offlineMode = offline
        defer { ModelHub.offlineMode = previousMode }

        do {
            try Task.checkCancellation()
            return try await operation()
        } catch {
            try Task.checkCancellation()
            throw Self.modelError(error, offline: offline, modelName: modelName)
        }
    }

    private func acquireTurn() async throws {
        try Task.checkCancellation()
        if !busy {
            busy = true
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if !busy {
                    busy = true
                    continuation.resume()
                } else {
                    waiters.append((waiterID, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: waiterID) }
        }
    }

    private func cancelWaiter(id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            let entry = waiters.remove(at: index)
            entry.continuation.resume(throwing: CancellationError())
        }
    }

    private func releaseTurn() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.continuation.resume()
        } else {
            busy = false
        }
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
