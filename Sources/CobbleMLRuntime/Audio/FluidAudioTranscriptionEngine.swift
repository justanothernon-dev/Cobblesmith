import Dispatch
import FluidAudio
import Foundation
import SmithCore
import SmithMLContract

/// Loads Parakeet Ultra and optional Nemotron 3 on demand and reuses them for subsequent files.
public actor FluidAudioTranscriptionEngine: TranscriptionEngine {
    private let parakeetCacheDirectory: URL
    private var loadedManager: AsrManager?
    private var loadedDiarizer: StreamedDiarizer?
    private var pendingManagers: [Bool: CoalescedLoad<AsrManager>] = [:]
    private var pendingDiarizers: [Bool: CoalescedLoad<StreamedDiarizer>] = [:]

    public init() {
        self.init(parakeetCacheDirectory: AsrModels.defaultCacheDirectory(for: .ultra))
    }

    init(parakeetCacheDirectory: URL) {
        self.parakeetCacheDirectory = parakeetCacheDirectory
        // Keep CLI stderr empty while FluidAudio continues to log through Unified Logging.
        AppLogger.mirrorsToConsole = false
    }

    /// Whether Parakeet Ultra is in memory, so the next transcription starts without a load.
    public var isLoaded: Bool { loadedManager != nil }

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
        if configuration.diarize {
            let diarizer = try await diarizer(offline: configuration.offline)
            let samples = try await diarizer.samples(from: stagedPCMURL)
            async let asrTask = Self.runASR(manager: manager, stagedPCMURL: stagedPCMURL, samples: samples)
            async let diarTask = diarizer.diarize(samples: samples)
            let (result, diarOutput) = try await (asrTask, diarTask)
            return Self.diarizedOutput(
                text: result.text, duration: duration, words: Self.words(from: result), diarization: diarOutput
            )
        }
        let result = try await Self.runASR(manager: manager, stagedPCMURL: stagedPCMURL)
        let words = Self.words(from: result)
        return RawTranscriptionOutput(
            text: result.text, duration: duration, words: words,
            segments: Self.segments(text: result.text, duration: duration, words: words)
        )
    }

    private static func runASR(
        manager: AsrManager, stagedPCMURL: URL, samples: [Float]? = nil
    ) async throws -> ASRResult {
        do {
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result: ASRResult
            if let samples {
                result = try await manager.transcribe(samples, decoderState: &decoderState)
            } else {
                result = try await manager.transcribe(stagedPCMURL, decoderState: &decoderState)
            }
            try Task.checkCancellation()
            return result
        } catch {
            try Task.checkCancellation()
            throw SmithError(
                code: "transcription_failed",
                message: "Parakeet Ultra transcription failed: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    static func diarizedOutput(
        text: String, duration: Double, words: [TranscriptWord], diarization: StreamedDiarizer.Output
    ) -> RawTranscriptionOutput {
        let aligned = SpeakerAligner.align(
            words: words, probabilities10ms: diarization.probabilities, frameCount: diarization.frameCount,
            numSpeakers: diarization.numSpeakers, duration: duration
        )
        return RawTranscriptionOutput(
            text: text, duration: duration, words: aligned.words,
            segments: words.isEmpty ? segments(text: text, duration: duration, words: []) : aligned.segments
        )
    }

    private static func words(from result: ASRResult) -> [TranscriptWord] {
        buildWordTimings(from: result.tokenTimings ?? []).map {
            TranscriptWord(word: $0.word, start: $0.startTime, end: $0.endTime)
        }
    }

    private func manager(configuration: EngineConfiguration) async throws -> AsrManager {
        try Task.checkCancellation()
        if let loadedManager {
            return loadedManager
        }
        let offline = configuration.offline
        let cache = parakeetCacheDirectory
        let load = pendingManagers[offline] ?? {
            let created = CoalescedLoad<AsrManager> {
                try await Self.loadParakeet(offline: offline, from: cache)
            }
            pendingManagers[offline] = created
            return created
        }()
        do {
            let loaded = try await load.value()
            if pendingManagers[offline] === load { pendingManagers[offline] = nil }
            loadedManager = loaded
            return loaded
        } catch {
            if await load.isFinished, pendingManagers[offline] === load {
                pendingManagers[offline] = nil
            }
            throw error
        }
    }

    private static func loadParakeet(offline: Bool, from cache: URL) async throws -> AsrManager {
        let modelName = "Parakeet Ultra"
        guard offline else {
            return try await AudioModelLoader.shared.load(offline: false, modelName: modelName) {
                let models = try await AsrModels.downloadAndLoad(to: cache, version: .ultra)
                return try await prepareManager(with: models)
            }
        }
        try Task.checkCancellation()
        // Detect interrupted bundles before Core ML opens them.
        guard AsrModels.modelsExist(at: cache, version: .ultra) else {
            throw AudioModelLoader.offlineCacheError(modelName: modelName)
        }
        do {
            let models = try AsrModels.loadLocal(from: cache, version: .ultra)
            return try await prepareManager(with: models)
        } catch {
            try Task.checkCancellation()
            throw AudioModelLoader.offlineCacheError(modelName: modelName)
        }
    }

    private static func prepareManager(with models: AsrModels) async throws -> AsrManager {
        try Task.checkCancellation()
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        return manager
    }

    private func diarizer(offline: Bool) async throws -> StreamedDiarizer {
        try Task.checkCancellation()
        if let loadedDiarizer {
            return loadedDiarizer
        }
        let load = pendingDiarizers[offline] ?? {
            let created = CoalescedLoad<StreamedDiarizer> {
                try await StreamedDiarizer.load(offline: offline)
            }
            pendingDiarizers[offline] = created
            return created
        }()
        do {
            let loaded = try await load.value()
            if pendingDiarizers[offline] === load { pendingDiarizers[offline] = nil }
            loadedDiarizer = loaded
            return loaded
        } catch {
            if await load.isFinished, pendingDiarizers[offline] === load {
                pendingDiarizers[offline] = nil
            }
            throw error
        }
    }

    static func segments(text: String, duration: Double, words: [TranscriptWord]) -> [TranscriptSegment] {
        guard !words.isEmpty else {
            return text.isEmpty ? [] : [TranscriptSegment(start: 0, end: duration, text: text)]
        }

        return TranscriptSegment.group(words: words)
    }
}

/// Confines synchronous Core ML inference to one serial queue off the cooperative pool.
actor StreamedDiarizer {
    private let queue = DispatchSerialQueue(label: "dev.cobblesmith.nemotron3-diarizer", qos: .userInitiated)
    private let diarizer: Nemotron3Diarizer

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    init(diarizer: sending Nemotron3Diarizer) {
        self.diarizer = diarizer
    }

    static func load(offline: Bool) async throws -> StreamedDiarizer {
        try await AudioModelLoader.shared.load(offline: offline, modelName: "Nemotron 3") {
            // FluidAudio deletes caches with obsolete checkpoints before its network guard runs.
            if offline && !AudioRuntimeCapabilities.hasCurrentNemotronCache() {
                throw AudioModelLoader.offlineCacheError(modelName: "Nemotron 3")
            }
            let models = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
            try Task.checkCancellation()
            return StreamedDiarizer(diarizer: Nemotron3Diarizer(config: .offline, models: models))
        }
    }

    struct Output: Sendable {
        let probabilities: [Float]
        let frameCount: Int
        let numSpeakers: Int
    }

    func samples(from url: URL) throws -> [Float] {
        try Task.checkCancellation()
        do {
            let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(url)
            try Task.checkCancellation()
            return samples
        } catch {
            try Task.checkCancellation()
            throw Self.failure(error)
        }
    }

    func diarize(
        samples: [Float], checkCancellation: @Sendable () throws -> Void = { try Task.checkCancellation() }
    ) throws -> Output {
        defer { diarizer.reset() }
        do {
            var probabilities: [Float] = []
            let sliceSize = 16_000
            for start in stride(from: 0, to: samples.count, by: sliceSize) {
                try checkCancellation()
                let end = min(start + sliceSize, samples.count)
                diarizer.appendAudio(Array(samples[start..<end]))
                for chunk in try diarizer.processBufferedAudio() {
                    probabilities.append(contentsOf: chunk.probabilities)
                }
            }
            try checkCancellation()
            for chunk in try diarizer.finishStream() {
                probabilities.append(contentsOf: chunk.probabilities)
            }
            try Task.checkCancellation()
            return Output(
                probabilities: probabilities, frameCount: diarizer.streamedFrameCount,
                numSpeakers: diarizer.config.numSpeakers
            )
        } catch {
            try Task.checkCancellation()
            throw Self.failure(error)
        }
    }

    private static func failure(_ error: any Error) -> SmithError {
        SmithError(
            code: "diarization_failed",
            message: "Nemotron 3 diarization failed: \(error.localizedDescription)",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
