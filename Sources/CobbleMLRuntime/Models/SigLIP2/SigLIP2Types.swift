// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/SigLIP2.
import Foundation
import SmithCore

/// Typed SigLIP 2 failures, classified here so callers never match Core ML wording.
enum SigLIP2Failure {
    static func invalidAsset(_ reason: String) -> SmithError {
        SmithError(
            code: "model_asset_invalid",
            message: "Invalid SigLIP 2 asset: \(reason).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models siglip2 to restore the model files."
        )
    }

    static func invalidInput(_ reason: String) -> SmithError {
        SmithError(code: "invalid_score_input", message: "Invalid SigLIP 2 input: \(reason).", exitCode: .usageError)
    }

    static func predictionFailed(_ reason: String) -> SmithError {
        SmithError(
            code: "photo_scoring_failed",
            message: "SigLIP 2 could not score this batch: \(reason).",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

/// Preprocessing and scoring constants the converter wrote to `config.json`.
struct SigLIP2Config: Codable, Sendable {
    let modelId: String
    let imageSize: Int
    let imageMean: [Float]
    let imageStd: [Float]
    let textLength: Int
    let logitScale: Float
    let logitBias: Float
    let embeddingDim: Int
    let precision: String

    enum CodingKeys: String, CodingKey {
        case modelId = "model_id"
        case imageSize = "image_size"
        case imageMean = "image_mean"
        case imageStd = "image_std"
        case textLength = "text_length"
        case logitScale = "logit_scale"
        case logitBias = "logit_bias"
        case embeddingDim = "embedding_dim"
        case precision
    }

    /// Package base name, such as `siglip2-base-patch16-256`.
    var name: String { modelId.split(separator: "/").last.map(String.init) ?? modelId }

    /// SigLIP's independent per-label probability: `sigmoid(scale · cosine + bias)`.
    func probability(cosine: Float) -> Float {
        1 / (1 + exp(-(logitScale * cosine + logitBias)))
    }
}
