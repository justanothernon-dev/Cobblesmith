import Foundation
import SmithCore

/// Deterministic sliding-window mean pooling for text longer than one EmbeddingGemma 2 pass. A sequence of
/// at most `singlePassLimit` tokens is embedded once; a longer one is cut into `windowSize`-token windows
/// that start `stride` tokens apart (so neighbours share `overlap` tokens), each window is embedded, and the
/// arithmetic mean of the window vectors is rescaled to unit length. Windows are slices of the one token
/// sequence, so a leading prefix such as `title: … | text: ` stays on window 0 only.
public enum WindowedTextEmbedder {
    public static let singlePassLimit = 512
    public static let windowSize = 450
    public static let overlap = 64
    public static let stride = windowSize - overlap

    public struct PooledResult: Sendable, Equatable {
        public let vector: [Float]
        public let windowCount: Int
        public let windowed: Bool

        public init(vector: [Float], windowCount: Int, windowed: Bool) {
            self.vector = vector
            self.windowCount = windowCount
            self.windowed = windowed
        }
    }

    /// `[tokens]` when the sequence fits one pass, otherwise its sliding windows.
    public static func planWindows(tokens: [Int32]) -> [[Int32]] {
        tokens.count <= singlePassLimit ? [tokens] : slidingWindows(tokens: tokens)
    }

    /// Embeds each planned window in order and returns the L2-normalized mean of the window vectors.
    public static func embed(
        tokens: [Int32],
        embedWindow: @Sendable ([Int32]) async throws -> [Float]
    ) async throws -> PooledResult {
        let windows = planWindows(tokens: tokens)
        var vectors: [[Float]] = []
        vectors.reserveCapacity(windows.count)
        for window in windows { vectors.append(try await embedWindow(window)) }
        return PooledResult(
            vector: try pooled(vectors), windowCount: windows.count, windowed: tokens.count > singlePassLimit
        )
    }

    /// Cuts `tokens` into windows of up to `windowSize` tokens starting `stride` apart, stopping at the first
    /// window that reaches the end, so every token is covered and no trailing window repeats a covered tail.
    static func slidingWindows(tokens: [Int32]) -> [[Int32]] {
        guard !tokens.isEmpty else { return [tokens] }
        var windows: [[Int32]] = []
        var start = 0
        while true {
            let end = min(start + windowSize, tokens.count)
            windows.append(Array(tokens[start..<end]))
            if end == tokens.count { return windows }
            start += stride
        }
    }

    /// The element-wise mean of equal-length vectors, rescaled to unit length.
    static func pooled(_ vectors: [[Float]]) throws -> [Float] {
        guard let dimension = vectors.first?.count, vectors.allSatisfy({ $0.count == dimension }) else {
            throw SmithError(
                code: "embedding_window_mismatch",
                message: "Window embeddings were missing or had different lengths.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        var sum = [Double](repeating: 0, count: dimension)
        for vector in vectors {
            for (index, value) in vector.enumerated() { sum[index] += Double(value) }
        }
        let count = Double(vectors.count)
        return l2Normalized(sum.map { Float($0 / count) })
    }

    /// Rescales `vector` to unit length, leaving a zero or non-finite vector as it is.
    static func l2Normalized(_ vector: [Float]) -> [Float] {
        let norm = vector.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return vector }
        return vector.map { $0 / norm }
    }
}
