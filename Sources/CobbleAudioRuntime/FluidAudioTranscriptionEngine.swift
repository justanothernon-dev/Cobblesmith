import FluidAudio
import Foundation
import SmithCore
import SmithMLContract

/// Loads Parakeet Ultra and optional Nemotron 3 on demand and reuses them for subsequent files.
public actor FluidAudioTranscriptionEngine: TranscriptionEngine {
    private static let loader = ModelLoader()
    private var loadedManager: AsrManager?
    private var loadedDiarizer: OfflineDiarizer?
    private var pendingManagers: [Bool: CoalescedLoad<AsrManager>] = [:]
    private var pendingDiarizers: [Bool: CoalescedLoad<OfflineDiarizer>] = [:]

    public init() {
        // Keep CLI stderr empty while FluidAudio continues to log through Unified Logging.
        AppLogger.mirrorsToConsole = false
    }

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
            try Task.checkCancellation()
            async let asrTask = Self.runASR(manager: manager, stagedPCMURL: stagedPCMURL)
            async let diarTask = diarizer.diarize(from: stagedPCMURL)
            let (result, diarOutput) = try await (asrTask, diarTask)
            let words = Self.words(from: result)
            let aligned = SpeakerAligner.align(
                words: words,
                probabilities10ms: diarOutput.probabilities,
                frameCount: diarOutput.frameCount,
                numSpeakers: diarOutput.numSpeakers,
                duration: duration
            )
            return RawTranscriptionOutput(
                text: result.text, duration: duration, words: aligned.words, segments: aligned.segments
            )
        }
        let result = try await Self.runASR(manager: manager, stagedPCMURL: stagedPCMURL)
        let words = Self.words(from: result)
        return RawTranscriptionOutput(
            text: result.text, duration: duration, words: words,
            segments: Self.segments(text: result.text, duration: duration, words: words)
        )
    }

    private static func runASR(manager: AsrManager, stagedPCMURL: URL) async throws -> ASRResult {
        do {
            var decoderState = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
            let result = try await manager.transcribe(stagedPCMURL, decoderState: &decoderState)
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
        let load = pendingManagers[offline] ?? {
            let created = CoalescedLoad<AsrManager> {
                try await Self.loader.load(offline: offline, modelName: "Parakeet Ultra") {
                    let models = try await AsrModels.downloadAndLoad(version: .ultra)
                    try Task.checkCancellation()
                    let manager = AsrManager(config: .default)
                    try await manager.loadModels(models)
                    return manager
                }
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

    private func diarizer(offline: Bool) async throws -> OfflineDiarizer {
        try Task.checkCancellation()
        if let loadedDiarizer {
            return loadedDiarizer
        }
        let load = pendingDiarizers[offline] ?? {
            let created = CoalescedLoad<OfflineDiarizer> {
                try await Self.loader.load(offline: offline, modelName: "Nemotron 3") {
                    try await OfflineDiarizer.load()
                }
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

/// Nemotron's model buffers and diarizer state are used by one inference at a time off the cooperative pool.
private actor OfflineDiarizer {
    private static let inferenceQueue = DispatchQueue(
        label: "dev.cobblesmith.nemotron3-diarizer",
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

    struct DiarizerOutput: Sendable {
        let probabilities: [Float]
        let frameCount: Int
        let numSpeakers: Int
    }

    private enum DiarizerPhase { case queued, resampling, inferring, done }

    /// Tracks queued/resampling/inferring phases so cancellation unwinds queued or post-resample callers immediately.
    private final class QueuedCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var phase: DiarizerPhase = .queued
        private var cancelled = false
        private var continuation: CheckedContinuation<DiarizerOutput, Error>?

        func attach(_ cont: CheckedContinuation<DiarizerOutput, Error>) {
            let earlyCancel = lock.withLock { () -> Bool in
                if cancelled || Task.isCancelled { cancelled = true; phase = .done; return true }
                continuation = cont
                return false
            }
            if earlyCancel { cont.resume(throwing: CancellationError()) }
        }

        func beginResampling() -> Bool {
            lock.withLock {
                guard !cancelled else { return false }
                phase = .resampling
                return true
            }
        }

        func beginInferring() -> Bool {
            let cont = lock.withLock { () -> CheckedContinuation<DiarizerOutput, Error>? in
                if cancelled { phase = .done; let pending = continuation; continuation = nil; return pending }
                phase = .inferring
                return nil
            }
            if let cont { cont.resume(throwing: CancellationError()); return false }
            return !lock.withLock { cancelled }
        }

        func cancel() {
            let cont = lock.withLock { () -> CheckedContinuation<DiarizerOutput, Error>? in
                cancelled = true
                guard phase == .queued || phase == .inferring else { return nil }
                phase = .done
                let pending = continuation
                continuation = nil
                return pending
            }
            cont?.resume(throwing: CancellationError())
        }

        func finish(_ result: Result<DiarizerOutput, Error>) {
            let cont = lock.withLock { () -> CheckedContinuation<DiarizerOutput, Error>? in
                phase = .done
                let pending = continuation
                continuation = nil
                return pending
            }
            cont?.resume(with: result)
        }
    }

    func diarize(from url: URL) async throws -> DiarizerOutput {
        try Task.checkCancellation()
        let diarizerBox = box
        let state = QueuedCancellation()
        do {
            let output: DiarizerOutput = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    state.attach(continuation)
                    Self.inferenceQueue.async {
                        guard state.beginResampling() else { return }
                        do {
                            let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(url)
                            guard state.beginInferring() else { return }
                            let (probs, frames) = try diarizerBox.diarizer.processComplete(samples)
                            state.finish(.success(DiarizerOutput(
                                probabilities: probs, frameCount: frames,
                                numSpeakers: diarizerBox.diarizer.config.numSpeakers
                            )))
                        } catch {
                            state.finish(.failure(error))
                        }
                    }
                }
            } onCancel: {
                state.cancel()
            }
            try Task.checkCancellation()
            return output
        } catch {
            try Task.checkCancellation()
            throw SmithError(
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
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if !busy {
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

    private static func modelError(_ error: any Error, offline: Bool, modelName: String) -> SmithError {
        if isOfflineCacheMiss(error, offline: offline) {
            return SmithError(
                code: "offline_model_unavailable",
                message: "\(modelName) models are missing from the local cache and network downloads are disabled.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble transcribe online without --offline to populate the model cache."
            )
        }
        return SmithError(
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
