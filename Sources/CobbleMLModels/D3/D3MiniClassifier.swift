import CoreGraphics
import Foundation
import SmithCore
import SmithMLContract

/// One `cobble classify` request: the question, the state text, and an optional image.
public struct D3ClassifyRequest: Sendable {
    public let options: ClassifyOptionSet
    public let question: String?
    public let text: String
    public let imageURL: URL?

    public init(options: ClassifyOptionSet, question: String? = nil, text: String = "", imageURL: URL? = nil) {
        self.options = options
        self.question = question
        self.text = text
        self.imageURL = imageURL
    }
}

/// Decision 3.0 mini on Core ML with only the buckets a request needs in memory. The shared token table,
/// tokenizer, and answer head load once; an image is encoded on the smallest vision bucket that holds it,
/// and the rendered prompt runs on the smallest text bucket that holds it, both on `.cpuAndGPU`.
public final class D3MiniClassifier: Sendable {
    public let modelID: String
    private let assets: D3Assets
    private let runtime: D3DynamicBucketRuntime

    private init(modelID: String, assets: D3Assets, runtime: D3DynamicBucketRuntime) {
        self.modelID = modelID
        self.assets = assets
        self.runtime = runtime
    }

    /// Prepares the pinned model in the cache (or, with `offline`, fails with `model_not_cached`) and reads
    /// its shared files. No bucket loads until a request needs it.
    public static func load(
        cache: ModelCacheManager = ModelCacheManager(),
        offline: Bool = false,
        idleTimeout: Duration = D3DynamicBucketRuntime.defaultIdleTimeout
    ) async throws -> D3MiniClassifier {
        let bundle = ModelManifest.decision3Mini
        let directory = try await cache.prepareLooseAssets(for: bundle, offline: offline)
        let assets = try D3Assets.load(from: directory)
        let runtime = D3DynamicBucketRuntime(
            modelRevision: String(bundle.revision.prefix(8)),
            idleTimeout: idleTimeout,
            loadBucket: { bucketID in
                try await cache.preparePackage(bucketID.packageName, of: bundle, offline: offline)
                return try await D3BucketLoader.load(bucketID, assets: assets)
            }
        )
        return D3MiniClassifier(modelID: bundle.id, assets: assets, runtime: runtime)
    }

    /// The buckets now in memory.
    public var loadedBucketIDs: Set<D3BucketID> {
        get async { await runtime.loadedBucketIDs }
    }

    public func classify(_ request: D3ClassifyRequest) async throws -> ClassifyResult {
        var images: [D3EncodedImage] = []
        if let imageURL = request.imageURL {
            images.append(try await encodeImage(at: imageURL))
        }
        let prompt = try D3Prompt.render(
            state: request.text, instructions: request.question, options: request.options,
            codes: assets.codes, imageTokens: images.map(\.count)
        )
        let ids = try assets.tokenizer.encode(prompt)
        return try await runtime.classify(D3BucketInput(
            kind: request.options.kind, optionKeys: request.options.optionKeys, tokenIDs: ids, images: images
        ))
    }

    private func encodeImage(at url: URL) async throws -> D3EncodedImage {
        let image = try D3ImagePreprocessor.loadImage(at: url)
        let patches = try D3ImagePreprocessor.patches(from: image, geometry: assets.vision)
        let bucketID = try D3BucketID.visionBucket(forPatches: patches.count)
        guard let bucket = try await runtime.bucket(bucketID) as? D3VisionBucket else {
            throw D3BucketLoader.predictionFailed("bucket \(bucketID.rawValue) is not a vision bucket")
        }
        return try await bucket.encode(patches)
    }
}
