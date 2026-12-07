import FluidAudio
import Foundation
import SmithCore
import SmithMLContract

/// Fills FluidAudio's own model cache for `cobble-ml warm`, so the first transcription or spoken reply
/// starts without a download. The models stay in FluidAudio's cache, not the Core ML model cache.
public enum AudioModelWarmer {
    /// Downloads and loads the models of one audio family. With `offline` nothing is downloaded and a
    /// missing model fails with `model_not_cached`.
    public static func warm(_ family: ModelFamily, offline: Bool) async throws {
        switch family {
        case .asr:
            try await warmSpeechToText(offline: offline)
        case .tts:
            try await warmTextToSpeech(offline: offline)
        case .embeddings, .siglip2, .d3Mini:
            throw SmithError(
                code: "unsupported_model_family",
                message: "\(family.rawValue) models are not audio models.",
                exitCode: .usageError
            )
        }
    }

    private static func warmSpeechToText(offline: Bool) async throws {
        do {
            try await FluidAudioTranscriptionEngine().prepare(
                configuration: EngineConfiguration(offline: offline, diarize: false)
            )
        } catch let error as SmithError where error.code == "offline_model_unavailable" {
            throw notCached("Parakeet Ultra", family: .asr)
        }
    }

    private static func warmTextToSpeech(offline: Bool) async throws {
        #if MLAudioTTS
        // FluidAudio's offline switch is process-wide; `warm` runs one family at a time.
        let previousMode = ModelHub.offlineMode
        ModelHub.offlineMode = offline
        defer { ModelHub.offlineMode = previousMode }
        do {
            try await PocketTtsSmallManager(model: .phonon31m).initialize()
        } catch DownloadError.networkDisabled, DownloadError.modelMissing {
            throw notCached("Phonon 31m", family: .tts)
        } catch {
            throw SmithError(
                code: "model_load_failed",
                message: "Could not load Phonon 31m: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        #else
        throw SmithError(
            code: "capability_not_built",
            message: "This cobble-ml was built without text-to-speech, so it has no tts models to warm.",
            exitCode: .usageError,
            remediation: "Rebuild with: \(MLRuntimePaths.buildCommand) --traits MLAudioTTS"
        )
        #endif
    }

    private static func notCached(_ modelName: String, family: ModelFamily) -> SmithError {
        SmithError(
            code: "model_not_cached",
            message: "\(modelName) is not in the local model cache and downloads are disabled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models \(family.rawValue) without --offline first."
        )
    }
}
