@testable import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Synchronization
import Testing

@Suite("Text embedding service and EmbeddingGemma 2 batching")
struct TextEmbeddingRuntimeTests {
    private struct EchoBackend: TextEmbeddingBackend {
        let modelID = "embeddinggemma-2-coreml-echo"

        func embed(texts: [String]) async throws -> EmbeddedTextBatch {
            EmbeddedTextBatch(modelID: modelID, vectors: texts.map { _ in [1, 0] }, promptTokens: texts.count)
        }
    }

    @Test("A failed load is reported to its callers and retried by the next request")
    func failedLoadIsRetried() async throws {
        let attempts = LockedCounter()
        let service = TextEmbeddingService {
            if attempts.increment() == 1 {
                throw SmithError(code: "model_not_cached", message: "Not cached yet.")
            }
            return EchoBackend()
        }
        let failure = await #expect(throws: SmithError.self) {
            _ = try await service.embed(texts: ["first"])
        }
        #expect(failure?.code == "model_not_cached")
        let afterFailure = await (loaded: service.isLoaded, loading: service.isLoading)
        #expect(!afterFailure.loaded)
        #expect(!afterFailure.loading)

        let batch = try await service.embed(texts: ["second", "third"])
        #expect(batch.vectors.count == 2)
        _ = try await service.embed(texts: ["fourth"])
        let loaded = await service.isLoaded
        #expect(loaded)
        #expect(attempts.value == 2)
    }

    @Test("isLoading is true only while the first load runs")
    func reportsLoadingWhileTheModelLoads() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let service = TextEmbeddingService {
            markStarted.yield()
            for await _ in gate { break }
            return EchoBackend()
        }
        async let pending = service.embed(texts: ["cold"])
        for await _ in started { break }
        let cold = await (loaded: service.isLoaded, loading: service.isLoading)
        #expect(cold.loading)
        #expect(!cold.loaded)
        release.yield()
        _ = try await pending
        let warm = await (loaded: service.isLoaded, loading: service.isLoading)
        #expect(warm.loaded)
        #expect(!warm.loading)
    }

    @Test("Best-fit packing pairs short texts up to eight slots / 256 tokens, and routes lone or >256 texts to embed_S")
    func plansPackedAndSingleCalls() {
        typealias Job = EmbeddingGemma2TextModel.Job
        #expect(EmbeddingGemma2TextModel.plan(tokenCounts: []).isEmpty)
        #expect(EmbeddingGemma2TextModel.plan(tokenCounts: [10, 300, 20, 512]) == [
            Job(indices: [2, 0], packed: true),
            Job(indices: [1], packed: false),
            Job(indices: [3], packed: false)
        ])
        // Nine short texts fill one 8-slot packed call, and the lone ninth text runs on embed_32 (packed: false).
        let nineShort = EmbeddingGemma2TextModel.plan(tokenCounts: [Int](repeating: 4, count: 9))
        #expect(nineShort == [
            Job(indices: Array(0..<8), packed: true),
            Job(indices: [8], packed: false)
        ])
        // Best-fit decreasing pairs [200, 50] into one 250-token bin even when separated by a 156-token item,
        // and routes the lone 156-token item to embed_256 (packed: false).
        let bestFit = EmbeddingGemma2TextModel.plan(tokenCounts: [200, 156, 50])
        #expect(bestFit == [
            Job(indices: [0, 2], packed: true),
            Job(indices: [1], packed: false)
        ])
        // A lone <=256 sequence avoids pack_256's 256x256 bias matrix and uses embed_<S> directly.
        #expect(EmbeddingGemma2TextModel.plan(tokenCounts: [256]) == [Job(indices: [0], packed: false)])
        #expect(EmbeddingGemma2TextModel.plan(tokenCounts: [18]) == [Job(indices: [0], packed: false)])
    }

    @Test("Vectors are rescaled to unit length, and a zero vector is left alone")
    func normalizesVectors() {
        let normalized = EmbeddingGemma2TextBackend.l2Normalized([3, 4])
        #expect(abs(normalized[0] - 0.6) < 1e-6)
        #expect(abs(normalized[1] - 0.8) < 1e-6)
        #expect(EmbeddingGemma2TextBackend.l2Normalized([0, 0]) == [0, 0])
        #expect(EmbeddingGemma2TextBackend.dimension == 768)
        #expect(EmbeddingGemma2TextBackend.maxTokens == 512)
    }

    @Test("The embed request accepts a texts array and rejects anything else")
    func decodesEmbedRequests() throws {
        let request = try EmbedRequest.decode(Data(#"{"texts":["task: search result | query: tea",""]}"#.utf8))
        #expect(request.texts == ["task: search result | query: tea", ""])
        for document in [#"{"texts":[]}"#, #"{"texts":"one"}"#, #"["one"]"#, ""] {
            let error = #expect(throws: SmithError.self) {
                _ = try EmbedRequest.decode(Data(document.utf8))
            }
            #expect(error?.code == "invalid_embed_request")
            #expect(error?.exitCode == .usageError)
        }
    }
}

/// A counter test doubles can bump from concurrent, escaping closures.
final class LockedCounter: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }

    @discardableResult
    func increment() -> Int {
        count.withLock { current in
            current += 1
            return current
        }
    }
}
