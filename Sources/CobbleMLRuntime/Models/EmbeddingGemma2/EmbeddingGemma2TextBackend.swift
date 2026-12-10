import Foundation
import os
import SmithCore
import SmithMLContract

/// EmbeddingGemma 2 Text as a `TextEmbeddingBackend`: each string is tokenized exactly as the caller wrote
/// it, with no task prefix added, and comes back as a 768-d L2-normalized vector. Text longer than 512 Gemma
/// tokens (counting `<bos>` and `<eos>`) is embedded in overlapping windows and mean-pooled by
/// `WindowedTextEmbedder`, and the batch reports `windowed`.
public struct EmbeddingGemma2TextBackend: TextEmbeddingBackend {
    public static let dimension = EmbeddingGemma2TextModel.dimension
    public static let maxTokens = EmbeddingGemma2TextModel.maxLength

    /// Vectors for one batch, before they are tagged with a model ID.
    struct Pooled: Equatable {
        let vectors: [[Float]]
        let promptTokens: Int
        let windowed: Bool
    }

    public let modelID: String
    private let model: EmbeddingGemma2TextModel

    /// Loads the pinned model on the Neural Engine, preparing the model cache first when it is not ready.
    public static func load(
        cache: ModelCacheManager = ModelCacheManager(), offline: Bool = false
    ) async throws -> EmbeddingGemma2TextBackend {
        let bundle = ModelManifest.embeddingGemma2Text
        let directory = try await cache.modelDirectory(for: bundle, offline: offline)
        let signposter = CobbleMLRuntime.signposter("embeddings")
        let interval = signposter.beginInterval("load")
        defer { signposter.endInterval("load", interval) }
        let model = try await EmbeddingGemma2TextModel.load(from: directory)
        CobbleMLRuntime.logger("embeddings").info("Loaded \(bundle.id, privacy: .public)")
        return EmbeddingGemma2TextBackend(modelID: bundle.id, model: model)
    }

    public func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        let pooled = try await Self.embed(texts: texts, tokenizer: model.tokenizer) { [model] sequences in
            try await model.embed(tokenized: sequences)
        }
        return EmbeddedTextBatch(
            modelID: modelID, vectors: pooled.vectors, promptTokens: pooled.promptTokens, windowed: pooled.windowed
        )
    }

    /// Tokenizes each text in full. A text that fits one pass is sent as `<bos>` + tokens + `<eos>`; a longer
    /// one is cut into content windows, each wrapped the same way, and its window vectors are mean-pooled.
    /// Every sequence of the batch goes to `embedSequences` in one call so short texts still share packed calls.
    static func embed(
        texts: [String],
        tokenizer: EmbeddingGemma2Tokenizer,
        embedSequences: @Sendable ([[Int32]]) async throws -> [[Float]]
    ) async throws -> Pooled {
        let contents = texts.map(tokenizer.tokenize)
        let specialTokens = 2
        let plans = contents.map { tokens in
            tokens.count + specialTokens <= maxTokens ? [tokens] : WindowedTextEmbedder.slidingWindows(tokens: tokens)
        }
        let sequences = plans.flatMap { $0.map { [tokenizer.bosId] + $0 + [tokenizer.eosId] } }
        let raw = try await embedSequences(sequences)
        guard raw.count == sequences.count else {
            throw SmithError(
                code: "embedding_count_mismatch",
                message: "The model returned \(raw.count) vectors for \(sequences.count) sequences.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        var vectors: [[Float]] = []
        vectors.reserveCapacity(plans.count)
        var offset = 0
        for plan in plans {
            let windowVectors = Array(raw[offset..<(offset + plan.count)])
            offset += plan.count
            vectors.append(try WindowedTextEmbedder.pooled(windowVectors))
        }
        return Pooled(
            vectors: vectors,
            promptTokens: contents.reduce(0) { $0 + $1.count + specialTokens },
            windowed: plans.contains { $0.count > 1 }
        )
    }

    /// The model answers in half precision, so each vector is rescaled to unit length in single precision.
    static func l2Normalized(_ vector: [Float]) -> [Float] {
        WindowedTextEmbedder.l2Normalized(vector)
    }
}
