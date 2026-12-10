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
        case .embeddings, .siglip2, .d3Mini, .embeddingsMedia:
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
        try await SpeechSynthesisService().prepare(model: .standard, offline: offline)
    }

    static func notCached(_ modelName: String, family: ModelFamily) -> SmithError {
        SmithError(
            code: "model_not_cached",
            message: "\(modelName) is not in the local model cache and downloads are disabled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models \(family.rawValue) without --offline first."
        )
    }
}
