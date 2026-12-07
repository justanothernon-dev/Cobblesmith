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
    private let loader: BackendLoader
    private let lane = NeuralEngineLane()

    public init(loader: @escaping @Sendable () async throws -> any TextEmbeddingBackend) {
        self.loader = BackendLoader(load: loader)
    }

    /// Whether the model is in memory and the next request runs without a load.
    public var isLoaded: Bool {
        get async { await loader.isLoaded }
    }

    /// Whether a first load or compile is running, so a caller can ask its client to retry shortly.
    public var isLoading: Bool {
        get async { await loader.isLoading }
    }

    public func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        let backend = try await loader.backend()
        return try await lane.run { try await backend.embed(texts: texts) }
    }
}

public extension TextEmbeddingService {
    /// EmbeddingGemma 2 Text from the model cache. With `offline` a model that is not cached fails with
    /// `model_not_cached` instead of downloading.
    static func embeddingGemma2Text(
        cache: ModelCacheManager = ModelCacheManager(), offline: Bool = false
    ) -> TextEmbeddingService {
        TextEmbeddingService { try await EmbeddingGemma2TextBackend.load(cache: cache, offline: offline) }
    }
}

/// Coalesces concurrent first requests onto one `CoalescedLoad` and keeps the loaded backend.
private actor BackendLoader {
    private let load: @Sendable () async throws -> any TextEmbeddingBackend
    private var loaded: (any TextEmbeddingBackend)?
    private var pending: CoalescedLoad<any TextEmbeddingBackend>?

    init(load: @escaping @Sendable () async throws -> any TextEmbeddingBackend) {
        self.load = load
    }

    var isLoaded: Bool { loaded != nil }
    var isLoading: Bool { loaded == nil && pending != nil }

    func backend() async throws -> any TextEmbeddingBackend {
        if let loaded { return loaded }
        let current = pending ?? {
            let created = CoalescedLoad<any TextEmbeddingBackend>(operation: load)
            pending = created
            return created
        }()
        do {
            let backend = try await current.value()
            if pending === current { pending = nil }
            loaded = backend
            return backend
        } catch {
            // A finished load failed for everyone, so the next request starts a fresh one.
            if await current.isFinished, pending === current { pending = nil }
            throw error
        }
    }
}

/// Runs one embedding batch at a time, first come first served, so batches never contend for the Neural
/// Engine. A caller cancelled while queued leaves the queue at once.
actor NeuralEngineLane {
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    func run<Output: Sendable>(_ operation: @Sendable () async throws -> Output) async throws -> Output {
        try await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        guard busy else {
            busy = true
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if busy {
                    waiters.append((waiterID, continuation))
                } else {
                    busy = true
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { await self.cancel(waiterID) }
        }
    }

    private func cancel(_ waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Hands the lane straight to the next waiter, so it stays busy until the queue is empty.
    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }
}
