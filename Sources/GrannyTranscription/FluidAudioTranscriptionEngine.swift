import FluidAudio
import Foundation
import GrannyCore

/// Loads Parakeet Ultra on demand and reuses it for subsequent files.
public actor FluidAudioTranscriptionEngine: TranscriptionEngine {
    private static let loader = ModelLoader()
    private var managerTask: Task<AsrManager, Error>?

    public init() {}

    public func prepare(configuration: EngineConfiguration) async throws {
        _ = try await manager(configuration: configuration)
    }

    public func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        let manager = try await manager(configuration: configuration)
        try Task.checkCancellation()
        do {
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(stagedPCMURL, decoderState: &decoderState)
            try Task.checkCancellation()
            let words = buildWordTimings(from: result.tokenTimings ?? []).map {
                TranscriptWord(word: $0.word, start: $0.startTime, end: $0.endTime)
            }
            return RawTranscriptionOutput(
                text: result.text,
                duration: duration,
                words: words,
                segments: Self.segments(text: result.text, duration: duration, words: words)
            )
        } catch {
            try Task.checkCancellation()
            throw GrannyError(
                code: "transcription_failed",
                message: "Parakeet Ultra transcription failed: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private func manager(configuration: EngineConfiguration) async throws -> AsrManager {
        try Task.checkCancellation()
        if let managerTask {
            return try await managerTask.value
        }
        let task = Task { try await Self.loader.load(offline: configuration.offline) }
        managerTask = task
        do {
            return try await task.value
        } catch {
            managerTask = nil
            throw error
        }
    }

    static func segments(text: String, duration: Double, words: [TranscriptWord]) -> [TranscriptSegment] {
        guard !words.isEmpty else {
            return text.isEmpty ? [] : [TranscriptSegment(start: 0, end: duration, text: text)]
        }

        var segments: [TranscriptSegment] = []
        var cue: [TranscriptWord] = []
        func flushCue() {
            guard let first = cue.first, let last = cue.last else { return }
            let cueText = cue.map(\.word).joined(separator: " ")
            segments.append(TranscriptSegment(start: first.start, end: last.end, text: cueText))
            cue.removeAll(keepingCapacity: true)
        }

        for word in words {
            if let first = cue.first, let last = cue.last,
               cue.count >= 25 || word.start - last.end > 1 || word.end - first.start > 12 {
                flushCue()
            }
            cue.append(word)
            if let lastCharacter = word.word.last, ".?!".contains(lastCharacter) {
                flushCue()
            }
        }
        flushCue()
        return segments
    }
}

/// Serializes model loads across engines because FluidAudio's offline flag is process-wide.
private actor ModelLoader {
    private var previous: Task<Void, Never>?

    func load(offline: Bool) async throws -> AsrManager {
        let priorLoad = previous
        let load = Task {
            await priorLoad?.value
            let previousMode = ModelHub.offlineMode
            ModelHub.offlineMode = offline
            defer { ModelHub.offlineMode = previousMode }

            do {
                let models = try await AsrModels.downloadAndLoad(version: .ultra)
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                return manager
            } catch {
                throw Self.modelError(error, offline: offline)
            }
        }
        previous = Task { _ = await load.result }
        return try await load.value
    }

    private static func modelError(_ error: any Error, offline: Bool) -> GrannyError {
        if isOfflineCacheMiss(error, offline: offline) {
            return GrannyError(
                code: "offline_model_unavailable",
                message: "Parakeet Ultra models are missing from the local cache and network downloads are disabled.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run granny transcribe online without --offline to populate the model cache."
            )
        }
        return GrannyError(
            code: "model_load_failed",
            message: "Could not load Parakeet Ultra: \(error.localizedDescription)",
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
