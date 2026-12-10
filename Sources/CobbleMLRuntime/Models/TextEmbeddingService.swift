import Foundation
import SmithCore
import SmithMLContract

/// A loaded text embedding model. `embed` tokenizes each string exactly as given, with no prefix added.
public protocol TextEmbeddingBackend: Sendable {
    var modelID: String { get }
    func embed(texts: [String]) async throws -> EmbeddedTextBatch
}

/// Loads a text embedding model on first use and runs one batch at a time. Requests that arrive while the
/// model is still loading share that single load, and a failed load is retried by the next request.
public final class TextEmbeddingService: Sendable {
    private let loader: LoadedOnce<any TextEmbeddingBackend>
    public let lane: SerialExecutionLane

    public init(
        lane: SerialExecutionLane = SerialExecutionLane(),
        loader: @escaping @Sendable () async throws -> any TextEmbeddingBackend
    ) {
        self.lane = lane
        self.loader = LoadedOnce { _ in try await loader() }
    }

    init(lane: SerialExecutionLane,
         loadForPolicy: @escaping @Sendable (Bool) async throws -> any TextEmbeddingBackend) {
        self.lane = lane
        self.loader = LoadedOnce(loadForPolicy: loadForPolicy)
    }

    /// Whether the model is in memory and the next request runs without a load.
    public var isLoaded: Bool {
        get async { await loader.isLoaded }
    }

    /// Whether a first load or compile is running, so a caller can ask its client to retry shortly.
    public var isLoading: Bool {
        get async { await loader.isLoading }
    }

    public func embed(texts: [String], offline: Bool = false) async throws -> EmbeddedTextBatch {
        let backend = try await loader.value(offline: offline)
        return try await lane.run { try await backend.embed(texts: texts) }
    }
}

public extension TextEmbeddingService {
    /// EmbeddingGemma 2 Text from the model cache. With `offline` a model that is not cached fails with
    /// `model_not_cached` instead of downloading.
    static func embeddingGemma2Text(
        cache: ModelCacheManager = ModelCacheManager(),
        offline: Bool = false,
        lane: SerialExecutionLane = SerialExecutionLane()
    ) -> TextEmbeddingService {
        TextEmbeddingService(lane: lane) { requestOffline in
            try await EmbeddingGemma2TextBackend.load(cache: cache, offline: offline || requestOffline)
        }
    }
}

/// Coalesces concurrent first requests onto one `CoalescedLoad` and keeps the loaded value. A failed load is
/// retried by the next request.
actor LoadedOnce<Value: Sendable> {
    private let load: @Sendable (Bool) async throws -> Value
    private var loaded: Value?
    private var pending: [Bool: CoalescedLoad<Value>] = [:]

    init(load: @escaping @Sendable () async throws -> Value) {
        self.load = { _ in try await load() }
    }

    init(loadForPolicy: @escaping @Sendable (Bool) async throws -> Value) {
        self.load = loadForPolicy
    }

    var isLoaded: Bool { loaded != nil }
    var isLoading: Bool { loaded == nil && !pending.isEmpty }

    func value(offline: Bool = false) async throws -> Value {
        if let loaded { return loaded }
        let current = pending[offline] ?? {
            let created = CoalescedLoad<Value> { [load] in try await load(offline) }
            pending[offline] = created
            return created
        }()
        do {
            let result = try await current.value()
            if pending[offline] === current { pending[offline] = nil }
            loaded = result
            return result
        } catch {
            // A finished load failed for everyone, so the next request starts a fresh one.
            if await current.isFinished, pending[offline] === current { pending[offline] = nil }
            throw error
        }
    }
}
