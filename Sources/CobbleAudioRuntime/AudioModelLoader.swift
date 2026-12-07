import FluidAudio
import Foundation
import SmithCore

/// Serializes model loads across engines because FluidAudio's offline flag is process-wide, while respecting
/// caller cancellation immediately so staged temp directories can unwind without waiting for a cold download.
actor AudioModelLoader {
    static let shared = AudioModelLoader()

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
