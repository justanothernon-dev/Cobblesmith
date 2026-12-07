import FluidAudio
import Foundation
import SmithCore

/// Serializes model loads across engines because FluidAudio's offline flag is process-wide, while respecting
/// caller cancellation immediately so staged temp directories can unwind without waiting for a cold download.
actor AudioModelLoader {
    static let shared = AudioModelLoader()

    private let lane = SerialExecutionLane()

    func load<Model: Sendable>(
        offline: Bool, modelName: String, operation: @Sendable @escaping () async throws -> Model
    ) async throws -> Model {
        try await lane.acquire()
        let result: Result<Model, any Error>
        do {
            let previousMode = ModelHub.offlineMode
            ModelHub.offlineMode = offline
            defer { ModelHub.offlineMode = previousMode }

            try Task.checkCancellation()
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        await lane.release()
        switch result {
        case let .success(model):
            return model
        case let .failure(error):
            try Task.checkCancellation()
            throw Self.modelError(error, offline: offline, modelName: modelName)
        }
    }

    private static func modelError(_ error: any Error, offline: Bool, modelName: String) -> SmithError {
        // An operation that already classified its failure keeps that classification.
        if let classified = error as? SmithError { return classified }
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
        #if MLAudioTTS
        case PocketTTSError.downloadFailed, PocketTTSError.modelNotFound,
             KokoroAneError.downloadFailed, KokoroAneError.voicePackMissing:
            return offline
        #endif
        case DownloadError.downloadFailed(_, let underlying):
            return isOfflineCacheMiss(underlying, offline: offline)
        default:
            return false
        }
    }
}
