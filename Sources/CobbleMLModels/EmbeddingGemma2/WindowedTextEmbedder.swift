import Foundation
import SmithCore

public enum WindowedTextEmbedder {
    public static let singlePassLimit = 512
    public static let windowSize = 450
    public static let stride = 386
    public static let overlap = 64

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

    public static func planWindows(tokens: [Int32]) -> [[Int32]] {
        _ = tokens
        return []
    }

    public static func embed(
        tokens: [Int32],
        embedWindow: @Sendable ([Int32]) async throws -> [Float]
    ) async throws -> PooledResult {
        _ = (tokens, embedWindow)
        throw SmithError(code: "not_implemented", message: "WindowedTextEmbedder.embed pending Slice 4")
    }
}
