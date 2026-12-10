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

/// The listener classifies bytes decoded in memory and can inspect and expire resident buckets.
public protocol WarmD3Classifying: Sendable {
    func classify(_ request: D3ClassifyRequest, image: CGImage?) async throws -> ClassifyResult
    var bucketIdleTimes: [D3BucketID: Duration] { get async }
    func evictExpiredBuckets() async
}

/// Decision 3.0 mini on Core ML with only the buckets a request needs in memory. The shared token table,
/// tokenizer, and answer head load once; an image is encoded on the smallest vision bucket that holds it,
/// and the rendered prompt runs on the smallest text bucket that holds it, both on `.cpuAndGPU`.
public final class D3MiniClassifier: D3BatchBackend, WarmD3Classifying {
    public let modelID: String
    private let assets: D3Assets
    /// A listener request can forbid downloads independently of earlier requests on the same classifier.
    @TaskLocal package static var requestIsOffline = false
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
        idleTimeout: Duration = D3DynamicBucketRuntime.defaultIdleTimeout,
        // Short-lived batch processes keep all three sizes through the run.
        maxIdleBuckets: Int = D3BucketID.textBuckets.count
    ) async throws -> D3MiniClassifier {
        let bundle = ModelManifest.decision3Mini
        let directory = try await cache.prepareLooseAssets(for: bundle, offline: offline || requestIsOffline)
        let assets = try D3Assets.load(from: directory)
        let runtime = D3DynamicBucketRuntime(
            modelRevision: String(bundle.revision.prefix(8)),
            idleTimeout: idleTimeout, maxIdleBuckets: maxIdleBuckets,
            loadBucket: { bucketID in
                try await cache.preparePackage(bucketID.packageName, of: bundle, offline: offline || requestIsOffline)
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
        try await classify(request, image: request.imageURL.map(D3ImagePreprocessor.loadImage(at:)))
    }

    public var bucketIdleTimes: [D3BucketID: Duration] {
        get async { await runtime.bucketIdleTimes }
    }

    public func evictExpiredBuckets() async {
        await runtime.evictExpiredBuckets()
    }

    public func classify(_ request: D3ClassifyRequest, image: CGImage?) async throws -> ClassifyResult {
        let prepared = try prepare(request, dimensions: image.map { ($0.width, $0.height) })
        return try await classify(prepared, image: image)
    }

    public func prepare(_ request: D3ClassifyRequest) async throws -> D3PreparedRequest {
        try prepare(request, dimensions: request.imageURL.map(UprightImageLoader.orientedPixelSize(at:)))
    }

    private func prepare(
        _ request: D3ClassifyRequest, dimensions: (width: Int, height: Int)?
    ) throws -> D3PreparedRequest {
        var vision: D3BucketID?
        var imageTokens: [Int] = []
        if let dimensions {
            let geometry = assets.vision
            let (height, width) = D3ImagePreprocessor.smartResize(
                height: dimensions.height, width: dimensions.width, factor: geometry.patchSize * geometry.mergeSize,
                minPixels: geometry.minPixels, maxPixels: geometry.maxPixels
            )
            let patches = (height / geometry.patchSize) * (width / geometry.patchSize)
            vision = try D3BucketID.visionBucket(forPatches: patches)
            imageTokens.append(patches / (geometry.mergeSize * geometry.mergeSize))
        }
        let prompt = try D3Prompt.render(
            state: request.text, instructions: request.question, options: request.options,
            codes: assets.codes, imageTokens: imageTokens
        )
        let tokenIDs = try assets.tokenizer.encode(prompt)
        let plan = D3BucketPlan(vision: vision, text: try D3BucketID.textBucket(forTokens: tokenIDs.count))
        return D3PreparedRequest(request: request, plan: plan, tokenIDs: tokenIDs)
    }

    public func classify(_ prepared: D3PreparedRequest) async throws -> ClassifyResult {
        try await classify(prepared, image: prepared.request.imageURL.map(D3ImagePreprocessor.loadImage(at:)))
    }

    private func classify(_ prepared: D3PreparedRequest, image: CGImage?) async throws -> ClassifyResult {
        let request = prepared.request
        var images: [D3EncodedImage] = []
        if let image { images.append(try await encodeImage(image)) }
        return try await runtime.classify(D3BucketInput(
            kind: request.options.kind, optionKeys: request.options.optionKeys,
            tokenIDs: prepared.tokenIDs, images: images
        ))
    }

    private func encodeImage(_ image: CGImage) async throws -> D3EncodedImage {
        let patches = try D3ImagePreprocessor.patches(from: image, geometry: assets.vision)
        let bucketID = try D3BucketID.visionBucket(forPatches: patches.count)
        return try await runtime.withBucket(bucketID) { instance in
            guard let bucket = instance as? D3VisionBucket else {
                throw D3BucketLoader.predictionFailed("bucket \(bucketID.rawValue) is not a vision bucket")
            }
            return try await bucket.encode(patches)
        }
    }
}
