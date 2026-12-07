import CoreML
import Foundation
import SmithCore
import SmithMLContract

/// One fixed-size Decision 3.0 mini Core ML model: three text buckets by prompt length in tokens and three
/// vision buckets by image size in patches. Each is a separate compiled model loaded only when needed.
public enum D3BucketID: String, Codable, Sendable, CaseIterable, Hashable {
    case e256 = "E256"
    case e640 = "E640"
    case e1536 = "E1536"
    case p320 = "P320"
    case p1536 = "P1536"
    case p3072 = "P3072"

    public static let textBuckets: [D3BucketID] = [.e256, .e640, .e1536]
    public static let visionBuckets: [D3BucketID] = [.p320, .p1536, .p3072]

    public var isTextBucket: Bool {
        switch self {
        case .e256, .e640, .e1536: true
        case .p320, .p1536, .p3072: false
        }
    }

    public var maxTokens: Int? {
        switch self {
        case .e256: 256
        case .e640: 640
        case .e1536: 1_536
        case .p320, .p1536, .p3072: nil
        }
    }

    public var maxPatches: Int? {
        switch self {
        case .e256, .e640, .e1536: nil
        case .p320: 320
        case .p1536: 1_536
        case .p3072: 3_072
        }
    }

    /// The compiled model this bucket loads, such as `d3_E256.mlmodelc` or `vision_P320.mlmodelc`.
    public var compiledModelName: String {
        (isTextBucket ? "d3_" : "vision_") + rawValue + ".mlmodelc"
    }

    /// The source Core ML package this bucket compiles from, such as `d3_E256.mlpackage`.
    public var packageName: String {
        (isTextBucket ? "d3_" : "vision_") + rawValue + ".mlpackage"
    }

    /// The smallest text bucket that holds `tokenCount` prompt tokens; longer prompts fail with
    /// `input_too_long` because nothing is ever truncated.
    public static func textBucket(forTokens tokenCount: Int) throws -> D3BucketID {
        guard let bucket = textBuckets.first(where: { tokenCount <= ($0.maxTokens ?? 0) }) else {
            throw SmithError(
                code: "input_too_long",
                message: "The classification prompt has \(tokenCount) tokens; Decision 3.0 mini reads at most "
                    + "1,536. Nothing was truncated.",
                exitCode: .usageError,
                remediation: "Shorten the text, pass fewer or shorter options, or classify the text in parts."
            )
        }
        return bucket
    }

    /// The smallest vision bucket that holds an image of `patchCount` patches.
    public static func visionBucket(forPatches patchCount: Int) throws -> D3BucketID {
        guard let bucket = visionBuckets.first(where: { patchCount <= ($0.maxPatches ?? 0) }) else {
            throw SmithError(
                code: "input_too_long",
                message: "The image needs \(patchCount) patches; Decision 3.0 mini reads at most 3,072.",
                exitCode: .usageError,
                remediation: "Pass a smaller image."
            )
        }
        return bucket
    }
}

/// Everything one text bucket needs to answer a question: the question's shape and option keys, and, for a
/// live model, the prompt's token IDs and any encoded images spliced into it.
public struct D3BucketInput: Sendable {
    public let kind: ClassifySchemaKind
    public let optionKeys: [String]
    public let tokenIDs: [Int]
    public let images: [D3EncodedImage]
    public let tokenCount: Int

    public init(
        kind: ClassifySchemaKind,
        optionKeys: [String],
        tokenIDs: [Int] = [],
        images: [D3EncodedImage] = [],
        tokenCount: Int? = nil
    ) {
        self.kind = kind
        self.optionKeys = optionKeys
        self.tokenIDs = tokenIDs
        self.images = images
        self.tokenCount = tokenCount ?? tokenIDs.count
    }
}

/// One image after the vision tower: its merged tokens `[count × hidden]` and its grid in patches.
public struct D3EncodedImage: Sendable {
    public let tokens: [Float]
    public let gridHeight: Int
    public let gridWidth: Int
    /// Merged image tokens; each covers a 2 × 2 block of patches.
    public let count: Int

    public init(tokens: [Float], gridHeight: Int, gridWidth: Int, count: Int) {
        self.tokens = tokens
        self.gridHeight = gridHeight
        self.gridWidth = gridWidth
        self.count = count
    }
}

/// A loaded bucket. Text buckets answer questions; vision buckets encode images for the live classifier.
public protocol D3BucketInstance: Sendable {
    var bucketID: D3BucketID { get }
    func evaluate(kind: ClassifySchemaKind, optionKeys: [String]) async throws -> [String: Double]
    /// Probabilities for `input`; by default it answers from the question's shape and keys alone.
    func evaluate(_ input: D3BucketInput) async throws -> [String: Double]
}

public extension D3BucketInstance {
    func evaluate(_ input: D3BucketInput) async throws -> [String: Double] {
        try await evaluate(kind: input.kind, optionKeys: input.optionKeys)
    }
}

/// Keeps only the Decision 3.0 mini buckets a run actually uses in memory. A bucket loads on first use
/// (concurrent requests share one `CoalescedLoad`), records when it was last used, and is dropped once it
/// has sat idle for `idleTimeout` (`ml.d3BucketIdleTimeout`, five minutes by default).
public actor D3DynamicBucketRuntime {
    public static let preferredComputeUnits: MLComputeUnits = .cpuAndGPU
    public static let defaultIdleTimeout: Duration = .seconds(300)

    public nonisolated let modelRevision: String
    public nonisolated let idleTimeout: Duration
    private let now: @Sendable () -> ContinuousClock.Instant
    private let loadBucket: @Sendable (D3BucketID) async throws -> any D3BucketInstance
    private var loaded: [D3BucketID: LoadedBucket] = [:]
    private var pending: [D3BucketID: CoalescedLoad<any D3BucketInstance>] = [:]

    private struct LoadedBucket {
        let instance: any D3BucketInstance
        var lastUsed: ContinuousClock.Instant
    }

    public init(
        modelRevision: String = "31d0a53b",
        idleTimeout: Duration = .seconds(300),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        loadBucket: @escaping @Sendable (D3BucketID) async throws -> any D3BucketInstance
    ) {
        self.modelRevision = modelRevision
        self.idleTimeout = idleTimeout
        self.now = now
        self.loadBucket = loadBucket
    }

    public var loadedBucketIDs: Set<D3BucketID> {
        Set(loaded.keys)
    }

    /// Drops every bucket that has not been used for `idleTimeout`.
    public func evictExpiredBuckets() {
        let current = now()
        let expired = loaded.filter { current - $0.value.lastUsed >= idleTimeout }
            .keys.sorted { $0.rawValue < $1.rawValue }
        guard !expired.isEmpty else { return }
        let signposter = CobbleMLModels.signposter("d3")
        let interval = signposter.beginInterval("bucket-evict")
        for bucketID in expired {
            loaded[bucketID] = nil
            CobbleMLModels.logger("d3").info("Evicted idle bucket \(bucketID.rawValue, privacy: .public)")
        }
        signposter.endInterval("bucket-evict", interval)
    }

    /// The bucket, loaded now if it is not in memory, marked as just used.
    public func bucket(_ bucketID: D3BucketID) async throws -> any D3BucketInstance {
        evictExpiredBuckets()
        if let cached = loaded[bucketID] {
            loaded[bucketID]?.lastUsed = now()
            return cached.instance
        }
        let load = pending[bucketID] ?? startLoad(bucketID)
        do {
            let instance = try await load.value()
            if pending[bucketID] === load { pending[bucketID] = nil }
            if let cached = loaded[bucketID] {
                loaded[bucketID]?.lastUsed = now()
                return cached.instance
            }
            loaded[bucketID] = LoadedBucket(instance: instance, lastUsed: now())
            return instance
        } catch {
            // A finished load failed for every waiter, so the next request starts a fresh one.
            if await load.isFinished, pending[bucketID] === load { pending[bucketID] = nil }
            throw error
        }
    }

    /// Answers one question from the smallest text bucket that holds its prompt.
    public func classify(_ input: D3BucketInput) async throws -> ClassifyResult {
        evictExpiredBuckets()
        let bucketID = try D3BucketID.textBucket(forTokens: input.tokenCount)
        let instance = try await bucket(bucketID)
        let probabilities = try await instance.evaluate(input)
        return Self.result(
            kind: input.kind, optionKeys: input.optionKeys, probabilities: probabilities,
            bucket: bucketID, modelRevision: modelRevision
        )
    }

    public func classifyText(
        tokenCount: Int,
        kind: ClassifySchemaKind,
        optionKeys: [String]
    ) async throws -> ClassifyResult {
        try await classify(D3BucketInput(kind: kind, optionKeys: optionKeys, tokenCount: tokenCount))
    }

    /// The answer with its top option: the most probable key, the first in option order on a tie. For a score
    /// the winner is the most probable level, and `probability` is that level's probability.
    static func result(
        kind: ClassifySchemaKind,
        optionKeys: [String],
        probabilities: [String: Double],
        bucket: D3BucketID,
        modelRevision: String
    ) -> ClassifyResult {
        let ordered = optionKeys.filter { probabilities[$0] != nil }
        let keys = ordered.isEmpty ? probabilities.keys.sorted() : ordered
        var winner: String?
        for key in keys where winner.map({ (probabilities[key] ?? 0) > (probabilities[$0] ?? 0) }) ?? true {
            winner = key
        }
        return ClassifyResult(
            kind: kind,
            winner: winner,
            probability: winner.flatMap { probabilities[$0] },
            probabilities: probabilities,
            bucket: bucket.rawValue,
            modelRevision: modelRevision
        )
    }

    private func startLoad(_ bucketID: D3BucketID) -> CoalescedLoad<any D3BucketInstance> {
        let loader = loadBucket
        let load = CoalescedLoad<any D3BucketInstance> {
            let signposter = CobbleMLModels.signposter("d3")
            let interval = signposter.beginInterval("bucket-load", id: signposter.makeSignpostID())
            defer { signposter.endInterval("bucket-load", interval) }
            let instance = try await loader(bucketID)
            CobbleMLModels.logger("d3").info("Loaded bucket \(bucketID.rawValue, privacy: .public)")
            return instance
        }
        pending[bucketID] = load
        return load
    }
}

public extension D3DynamicBucketRuntime {
    /// `ml.d3BucketIdleTimeout` from the user's config, such as `"5m"`; `"never"` keeps buckets loaded until
    /// the process exits. An unset value means five minutes; an unparseable one fails with `invalid_config`.
    static func idleTimeout(
        configuredIn config: SmithConfig, at url: URL = SmithConfigLoader.defaultURL
    ) throws -> Duration {
        let raw = config.domainConfig(MLRuntimeSettings.self, for: "ml")?.d3BucketIdleTimeout
        try SmithDurationParser.validate(raw, key: "ml.d3BucketIdleTimeout", at: url)
        guard let raw, let parsed = SmithDurationParser.idleTimeoutSeconds(raw) else { return defaultIdleTimeout }
        return parsed.seconds.map { .seconds($0) } ?? .seconds(Int64(Int32.max))
    }
}

/// The `ml` section of `~/.config/cobble/config.json` as far as the classifier reads it.
private struct MLRuntimeSettings: Decodable {
    let d3BucketIdleTimeout: String?
}
