// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/SigLIP2.
@preconcurrency import CoreML
import CoreGraphics
import Foundation
import ImageIO
import SmithCore
import SmithMLContract

/// SigLIP 2 Base-256's Core ML towers, loaded in two stages so they never sit in memory together: the text
/// tower loads for `embedLabels` and is released by `unloadTextTower`, and only then does the image tower
/// load for `scoreImages`. Both run on `.cpuAndGPU`, leaving the Neural Engine to the embedding model.
public actor SigLIP2CoreMLTowerLoader: SigLIP2TowerLoader {
    public nonisolated let modelRevision: String
    public nonisolated let computeUnits: MLComputeUnits

    private let directory: URL
    private let config: SigLIP2Config
    private let tokenizer: SigLIP2Tokenizer
    private var textModel: MLModel?
    private var imageModel: MLModel?

    private init(
        directory: URL, config: SigLIP2Config, tokenizer: SigLIP2Tokenizer, modelRevision: String,
        computeUnits: MLComputeUnits
    ) {
        self.directory = directory
        self.config = config
        self.tokenizer = tokenizer
        self.modelRevision = modelRevision
        self.computeUnits = computeUnits
    }

    /// Prepares the model from the cache (downloading it unless `offline`) and reads its config and
    /// tokenizer. Neither tower loads until it is first used.
    public static func load(
        cache: ModelCacheManager = ModelCacheManager(),
        offline: Bool = false,
        computeUnits: MLComputeUnits = SigLIP2PhotoScorer.preferredComputeUnits
    ) async throws -> SigLIP2CoreMLTowerLoader {
        let bundle = ModelManifest.sigLIP2Base256
        let directory = try await cache.modelDirectory(for: bundle, offline: offline)
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
              let config = try? JSONDecoder().decode(SigLIP2Config.self, from: data) else {
            throw SigLIP2Failure.invalidAsset("config.json is missing or malformed in \(directory.path)")
        }
        let tokenizer = try SigLIP2Tokenizer(
            tokenizerJsonURL: directory.appendingPathComponent("tokenizer.json"), length: config.textLength
        )
        return SigLIP2CoreMLTowerLoader(
            directory: directory, config: config, tokenizer: tokenizer,
            modelRevision: String(bundle.revision.prefix(8)), computeUnits: computeUnits
        )
    }

    /// Wraps bare zero-shot labels (such as `"receipt"` or `"drinks menu"`) in SigLIP 2's canonical caption prompt
    /// while passing caller-supplied caption phrases through unchanged.
    public static func zeroShotPrompt(for label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let captionPrefixes = ["this is ", "a photo ", "an image ", "a picture ", "a screenshot "]
        if captionPrefixes.contains(where: { lower.hasPrefix($0) })
            || trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!") {
            return trimmed
        }
        return "This is a photo of \(trimmed)."
    }

    /// One L2-normalized text embedding per label, from the text tower.
    public func embedLabels(_ labels: [String]) async throws -> [[Float]] {
        let model = try await textTower()
        var embeddings: [[Float]] = []
        for label in labels {
            let ids = try tokenizer.encode(Self.zeroShotPrompt(for: label))
            let input = try MLMultiArray(shape: [1, NSNumber(value: ids.count)], dataType: .int32)
            let pointer = input.dataPointer.assumingMemoryBound(to: Int32.self)
            for (index, id) in ids.enumerated() { pointer[index] = id }
            let output = try await predict(model, ["input_ids": MLFeatureValue(multiArray: input)])
            embeddings.append(try Self.vector(output, name: "text_embeds"))
        }
        return embeddings
    }

    /// Drops the text tower's `MLModel`, about 539 MB, before the image tower loads.
    public func unloadTextTower() async {
        textModel = nil
    }

    /// Scores every preview against every label, in input order then label order.
    public func scoreImages(
        _ inputs: [PhotoPreviewScoreInput],
        labels: [String],
        labelEmbeddings: [[Float]]
    ) async throws -> [SigLIP2RawImageScore] {
        guard labels.count == labelEmbeddings.count, !labels.isEmpty else {
            throw SigLIP2Failure.invalidInput("expected one embedding per label")
        }
        let model = try await imageTower()
        var scores: [SigLIP2RawImageScore] = []
        for input in inputs {
            try Task.checkCancellation()
            let image = try Self.decodeImage(at: input.previewPath)
            let pixels = try SigLIP2ImagePreprocessor.pixels(from: image, config: config)
            let size = NSNumber(value: config.imageSize)
            let array = try MLMultiArray(shape: [1, 3, size, size], dataType: .float32)
            let destination = array.dataPointer.assumingMemoryBound(to: Float.self)
            pixels.withUnsafeBufferPointer { source in
                for index in source.indices { destination[index] = source[index] }
            }
            let output = try await predict(model, ["pixel_values": MLFeatureValue(multiArray: array)])
            let imageEmbedding = try Self.vector(output, name: "image_embeds")
            for (label, embedding) in zip(labels, labelEmbeddings) {
                let cosine = try Self.dotProduct(embedding, imageEmbedding)
                let probability = Double(config.probability(cosine: cosine))
                scores.append(SigLIP2RawImageScore(
                    mediaAssetId: input.mediaAssetId, label: label,
                    score: (probability * 10_000).rounded() / 10_000, degraded: input.degraded
                ))
            }
        }
        return scores
    }

    private func textTower() async throws -> MLModel {
        if let textModel { return textModel }
        let model = try await loadModel(tower: "text")
        textModel = model
        return model
    }

    private func imageTower() async throws -> MLModel {
        if let imageModel { return imageModel }
        let model = try await loadModel(tower: "image")
        imageModel = model
        return model
    }

    private func loadModel(tower: String) async throws -> MLModel {
        let name = "\(config.name)-\(tower)-\(config.precision).mlmodelc"
        let url = directory.appendingPathComponent(name, isDirectory: true)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw SigLIP2Failure.invalidAsset("\(name) is missing from \(directory.path)")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        do {
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        } catch {
            throw SmithError(
                code: "model_load_failed",
                message: "Could not load the SigLIP 2 \(tower) tower: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble ml warm --models siglip2 to rebuild the model cache."
            )
        }
    }

    private func predict(_ model: MLModel, _ features: [String: MLFeatureValue]) async throws -> MLFeatureProvider {
        do {
            return try await model.prediction(from: MLDictionaryFeatureProvider(dictionary: features))
        } catch {
            throw SigLIP2Failure.predictionFailed(error.localizedDescription)
        }
    }

    static func decodeImage(at path: String) throws -> CGImage {
        do {
            return try UprightImageLoader.decode(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw SigLIP2Failure.invalidInput("could not read the preview image at \(path)")
        }
    }

    static func dotProduct(_ text: [Float], _ image: [Float]) throws -> Float {
        guard !image.isEmpty, text.count == image.count else {
            throw SigLIP2Failure.predictionFailed("the text and image towers returned incompatible embeddings")
        }
        return zip(text, image).reduce(0) { $0 + $1.0 * $1.1 }
    }

    private static func vector(_ output: MLFeatureProvider, name: String) throws -> [Float] {
        guard let array = output.featureValue(for: name)?.multiArrayValue else {
            throw SigLIP2Failure.predictionFailed("the model returned no \(name)")
        }
        return (0..<array.count).map { array[$0].floatValue }
    }
}
