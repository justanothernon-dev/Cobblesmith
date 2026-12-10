// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
@preconcurrency import CoreML
import Foundation
import SmithCore
import SmithMLContract

/// The five fp16 inputs of one `vision_<budget>` call, padded to the budget's full patch count.
struct VisionInputs {
    let patches: MLMultiArray
    let positions: MLMultiArray
    let positionEmbeddings: MLMultiArray
    let valid: MLMultiArray
    let pool: MLMultiArray
    let total: Int
    /// Patch columns of the resized image and its width in pixels.
    let columns: Int
    let width: Int

    init(total: Int, tokens: Int, columns: Int, width: Int) throws {
        func array(_ shape: [Int], fill: Float16) throws -> MLMultiArray {
            let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: .float16)
            array.dataPointer.assumingMemoryBound(to: Float16.self).update(repeating: fill, count: array.count)
            return array
        }
        let width = EmbeddingGemma2Vision.patchValues
        patches = try array([1, total, width], fill: 0)
        positions = try array([1, total, 2], fill: -1)
        positionEmbeddings = try array([1, total, width], fill: 0)
        valid = try array([1, total], fill: 0)
        pool = try array([tokens, total], fill: 0)
        self.total = total
        self.columns = columns
        self.width = width
    }

    /// One 16 px patch: its pixels in [0, 1] as [16 rows][16 columns][RGB], its grid position, its summed x/y
    /// position embeddings, and its weight in the 3x3 average pool (groups numbered row-major).
    func write(row: Int, column: Int, pixels: [UInt8], table: UnsafeBufferPointer<Float16>) {
        let patch = row * columns + column
        let size = EmbeddingGemma2Vision.patchSize
        let values = EmbeddingGemma2Vision.patchValues
        let pooling = EmbeddingGemma2Vision.pooling
        let patchPointer = patches.dataPointer.assumingMemoryBound(to: Float16.self)
        let embeddingPointer = positionEmbeddings.dataPointer.assumingMemoryBound(to: Float16.self)
        let base = patch * values
        for line in 0..<size {
            for dot in 0..<size {
                let pixel = ((row * size + line) * width + column * size + dot) * 4
                let offset = base + (line * size + dot) * 3
                for channel in 0..<3 { patchPointer[offset + channel] = Float16(Float(pixels[pixel + channel]) / 255) }
            }
        }
        let positionPointer = positions.dataPointer.assumingMemoryBound(to: Float16.self)
        positionPointer[patch * 2] = Float16(column)
        positionPointer[patch * 2 + 1] = Float16(row)
        valid.dataPointer.assumingMemoryBound(to: Float16.self)[patch] = 1
        let xRow = column * values
        let yRow = (EmbeddingGemma2Vision.tableRows + row) * values
        for channel in 0..<values {
            embeddingPointer[base + channel] = Float16(Float(table[xRow + channel]) + Float(table[yRow + channel]))
        }
        let group = (column / pooling) + (columns / pooling) * (row / pooling)
        pool.dataPointer.assumingMemoryBound(to: Float16.self)[group * total + patch] = Float16(1.0 / 9.0)
    }

    func provider() throws -> MLDictionaryFeatureProvider {
        try MLDictionaryFeatureProvider(dictionary: [
            "patches": MLFeatureValue(multiArray: patches), "positions": MLFeatureValue(multiArray: positions),
            "position_embeddings": MLFeatureValue(multiArray: positionEmbeddings),
            "valid": MLFeatureValue(multiArray: valid), "pool": MLFeatureValue(multiArray: pool)
        ])
    }
}

/// Embeds media files for `cobble-ml embed-media`: the text model (Neural Engine) and each GPU encoder load
/// once from the model cache on first use, concurrent first requests share one `CoalescedLoad`, and every
/// vector comes back under the text model's ID because media and text share one vector space.
public final class EmbeddingGemma2MediaService: Sendable {
    private let textModel: LoadedOnce<EmbeddingGemma2TextModel>
    private let audioModel: LoadedOnce<EmbeddingGemma2Audio>
    private let visionModels: [EmbeddingGemma2Vision.Budget: LoadedOnce<EmbeddingGemma2Vision>]

    public init(cache: ModelCacheManager = ModelCacheManager(), offline: Bool = false) {
        let text = LoadedOnce {
            try await EmbeddingGemma2TextModel.load(
                from: cache.modelDirectory(for: ModelManifest.embeddingGemma2Text, offline: offline)
            )
        }
        textModel = text
        audioModel = LoadedOnce {
            try await EmbeddingGemma2Audio.load(
                text: text.value(),
                directory: cache.modelDirectory(for: ModelManifest.embeddingGemma2Audio, offline: offline)
            )
        }
        visionModels = Dictionary(uniqueKeysWithValues: EmbeddingGemma2Vision.Budget.allCases.map { budget in
            (budget, LoadedOnce {
                try await EmbeddingGemma2Vision.load(
                    text: text.value(),
                    directory: cache.modelDirectory(for: ModelManifest.embeddingGemma2Vision, offline: offline),
                    budget: budget
                )
            })
        })
    }

    /// One L2-normalized 768-d vector per file, in order. A recording longer than one window is mean-pooled.
    public func embed(_ request: EmbedMediaRequest) async throws -> EmbeddedTextBatch {
        let request = try request.validated()
        let urls = request.paths.map { URL(fileURLWithPath: $0) }
        let signposter = CobbleMLRuntime.signposter("embed-media")
        let interval = signposter.beginInterval("embed-media")
        defer { signposter.endInterval("embed-media", interval) }
        switch request.modality {
        case .audio:
            let audio = try await audioModel.value()
            var vectors: [[Float]] = []
            var tokens = 0
            var windowed = false
            for url in urls {
                let samples = try await EmbeddingGemma2Audio.samples(contentsOf: url)
                let windows = try await audio.embed(samples: samples)
                vectors.append(try EmbeddingGemma2Audio.poolWindows(windows))
                tokens += Self.audioTokens(sampleCount: samples.count)
                windowed = windowed || windows.count > 1
            }
            return EmbeddedTextBatch(
                modelID: ModelManifest.embeddingGemma2TextModelID, vectors: vectors, promptTokens: tokens,
                windowed: windowed
            )
        case .image:
            let budget = EmbeddingGemma2Vision.Budget(request.visionBudget ?? .fast)
            guard let loader = visionModels[budget] else { throw EmbeddingGemma2Media.failed("no vision budget") }
            let vision = try await loader.value()
            let embedded = try await EmbeddingGemma2Media.boundedMap(
                urls, maxInFlight: EmbeddingGemma2Vision.maxInFlight
            ) { url in try await vision.embed(image: EmbeddingGemma2Vision.image(contentsOf: url)) }
            return EmbeddedTextBatch(
                modelID: ModelManifest.embeddingGemma2TextModelID, vectors: embedded.map(\.vector),
                promptTokens: embedded.reduce(0) { $0 + $1.tokens + 4 }
            )
        }
    }

    /// Text-model tokens one recording costs: each window's audio tokens plus its four special tokens.
    static func audioTokens(sampleCount: Int) -> Int {
        EmbeddingGemma2Audio.windowStarts(sampleCount: sampleCount).reduce(0) { total, start in
            let samples = min(EmbeddingGemma2Audio.windowSamples, sampleCount - start)
            return total + EmbeddingGemma2Audio.tokenCount(
                validFrames: EmbeddingGemma2Audio.validFrames(samples: samples)
            ) + 4
        }
    }
}

/// Shared helpers of the media encoders.
enum EmbeddingGemma2Media {
    static func loadModel(
        _ url: URL, functionName: String?, computeUnits: MLComputeUnits
    ) async throws -> MLModel {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw invalidAsset("\(url.lastPathComponent) is missing from \(url.deletingLastPathComponent().path)")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        configuration.functionName = functionName
        do {
            return try await MLModel.load(contentsOf: url, configuration: configuration)
        } catch {
            throw SmithError(
                code: "model_load_failed",
                message: "Could not load \(url.lastPathComponent): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble ml warm --models embeddings-media to rebuild the model cache."
            )
        }
    }

    /// `transform` over `items`, in order, with at most `maxInFlight` running at once.
    static func boundedMap<Item: Sendable, Output: Sendable>(
        _ items: [Item], maxInFlight: Int, _ transform: @escaping @Sendable (Item) async throws -> Output
    ) async throws -> [Output] {
        try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var results = [Output?](repeating: nil, count: items.count)
            var next = 0
            func addNext() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                next += 1
                group.addTask { (index, try await transform(item)) }
            }
            for _ in 0..<min(max(maxInFlight, 1), items.count) { addNext() }
            for try await (index, output) in group {
                results[index] = output
                addNext()
            }
            return results.compactMap { $0 }
        }
    }

    static func invalidAsset(_ reason: String) -> SmithError {
        SmithError(
            code: "model_asset_invalid",
            message: "Invalid EmbeddingGemma 2 media asset: \(reason).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models embeddings-media to restore the model files."
        )
    }

    static func failed(_ reason: String) -> SmithError {
        SmithError(
            code: "embedding_failed",
            message: "EmbeddingGemma 2 could not embed this media: \(reason).",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
