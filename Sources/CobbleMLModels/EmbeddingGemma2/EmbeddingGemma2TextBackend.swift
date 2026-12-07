import Foundation
import os
import SmithCore
import SmithMLContract

/// EmbeddingGemma 2 Text as a `TextEmbeddingBackend`: each string is tokenized exactly as the caller wrote
/// it, with no task prefix added, and comes back as a 768-d L2-normalized vector. Text past 512 tokens is
/// dropped.
public struct EmbeddingGemma2TextBackend: TextEmbeddingBackend {
    public static let dimension = EmbeddingGemma2TextModel.dimension
    public static let maxTokens = EmbeddingGemma2TextModel.maxLength

    public let modelID: String
    private let model: EmbeddingGemma2TextModel

    /// Loads the pinned model on the Neural Engine, preparing the model cache first when it is not ready.
    public static func load(
        cache: ModelCacheManager = ModelCacheManager(), offline: Bool = false
    ) async throws -> EmbeddingGemma2TextBackend {
        let bundle = ModelManifest.embeddingGemma2Text
        let directory = try await cache.modelDirectory(for: bundle, offline: offline)
        let signposter = CobbleMLModels.signposter("embeddings")
        let interval = signposter.beginInterval("load")
        defer { signposter.endInterval("load", interval) }
        let model = try await EmbeddingGemma2TextModel.load(from: directory)
        CobbleMLModels.logger("embeddings").info("Loaded \(bundle.id, privacy: .public)")
        return EmbeddingGemma2TextBackend(modelID: bundle.id, model: model)
    }

    public func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        let tokenized = texts.map { model.tokenizer.encode($0, maxLength: Self.maxTokens) }
        let vectors = try await model.embed(tokenized: tokenized).map(Self.l2Normalized)
        return EmbeddedTextBatch(
            modelID: modelID, vectors: vectors, promptTokens: tokenized.reduce(0) { $0 + $1.count }
        )
    }

    /// The model answers in half precision, so each vector is rescaled to unit length in single precision.
    static func l2Normalized(_ vector: [Float]) -> [Float] {
        let norm = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return vector }
        return vector.map { $0 / norm }
    }
}
