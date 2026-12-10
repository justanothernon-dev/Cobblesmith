import CobbleMLRuntime
import Foundation
import Testing

@Suite("Long-Chunk Deterministic Sliding-Window Text Embeddings")
struct WindowedTextEmbedderTests {
    @Test("S-08: <=512 tokens run single pass while 1,200 tokens split into 3 windows (450/386/64) and L2-mean-pool")
    func slidingWindowSplits1200TokensInto3WindowsAndMatchesL2NormalizedMean() async throws {
        let shortTokens = (1...512).map(Int32.init)
        let shortWindows = WindowedTextEmbedder.planWindows(tokens: shortTokens)
        #expect(shortWindows.count == 1)
        #expect(shortWindows.first == shortTokens)

        let shortPooled = try await WindowedTextEmbedder.embed(tokens: shortTokens) { window in
            #expect(window == shortTokens)
            return Self.basisVector(index: 0)
        }
        #expect(shortPooled.windowed == false)
        #expect(shortPooled.windowCount == 1)

        // Simulate a 1,200-token sequence with leading prefix tokens [9001, 9002, 9003] ("title: ... | text: ").
        var longTokens = [Int32(9_001), Int32(9_002), Int32(9_003)]
        longTokens.append(contentsOf: (4...1_200).map(Int32.init))
        #expect(longTokens.count == 1_200)

        let planned = WindowedTextEmbedder.planWindows(tokens: longTokens)
        #expect(planned.count == 3)
        #expect(planned[0].count == 450)
        #expect(planned[1].count == 450)
        #expect(planned[2].count == 428)
        #expect(Array(planned[0].suffix(64)) == Array(planned[1].prefix(64)))
        #expect(Array(planned[1].suffix(64)) == Array(planned[2].prefix(64)))
        #expect(planned[0].starts(with: [9_001, 9_002, 9_003]))
        #expect(!planned[1].contains(9_001))
        #expect(!planned[2].contains(9_001))

        let mockVectors: [[Float]] = [
            Self.weightedVector(first: 1.0, second: 0.0, third: 0.0),
            Self.weightedVector(first: 0.0, second: 2.0, third: 0.0),
            Self.weightedVector(first: 0.0, second: 0.0, third: 2.0)
        ]
        let callIndex = WindowCounter()
        let pooled = try await WindowedTextEmbedder.embed(tokens: longTokens) { _ in
            let current = callIndex.next()
            return mockVectors[current]
        }

        #expect(pooled.windowed == true)
        #expect(pooled.windowCount == 3)
        #expect(pooled.vector.count == 768)

        // Mean of [(1,0,0,...), (0,2,0,...), (0,0,2,...)] is (1/3, 2/3, 2/3, 0,...), norm = 1.0!
        // Wait: sqrt((1/3)^2 + (2/3)^2 + (2/3)^2) = sqrt(1/9 + 4/9 + 4/9) = 1.0 -> L2-normalized = (1/3, 2/3, 2/3)!
        #expect(abs(pooled.vector[0] - (1.0 / 3.0)) < 1e-5)
        #expect(abs(pooled.vector[1] - (2.0 / 3.0)) < 1e-5)
        #expect(abs(pooled.vector[2] - (2.0 / 3.0)) < 1e-5)
        for dim in 3..<768 {
            #expect(abs(pooled.vector[dim]) < 1e-5)
        }
    }

    private static func basisVector(index: Int) -> [Float] {
        var vector = [Float](repeating: 0, count: 768)
        vector[index] = 1.0
        return vector
    }

    private static func weightedVector(first: Float, second: Float, third: Float) -> [Float] {
        var vector = [Float](repeating: 0, count: 768)
        vector[0] = first
        vector[1] = second
        vector[2] = third
        return vector
    }
}

private final class WindowCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }
}
