// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
@preconcurrency import CoreML
import CoreGraphics
import Foundation
import SmithCore

/// GPU-placed `EmbeddingGemma 2` audio encoder (`EmbeddingGemma2Audio.mlmodelc` -> `EmbeddingGemma2TextModel`).
public final class EmbeddingGemma2Audio: Sendable {
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndGPU
    public static let sampleRate = 16_000
    public static let windowSamples = 160_000

    public struct Window: Sendable, Equatable {
        public let start: TimeInterval
        public let duration: TimeInterval
        public let embedding: [Float]

        public init(start: TimeInterval, duration: TimeInterval, embedding: [Float]) {
            self.start = start
            self.duration = duration
            self.embedding = embedding
        }
    }

    public static func validFrames(samples: Int) -> Int {
        _ = samples
        return -1
    }

    public static func tokenCount(validFrames: Int) -> Int {
        _ = validFrames
        return -1
    }

    public static func poolWindows(_ windows: [Window]) throws -> [Float] {
        _ = windows
        throw SmithError(code: "not_implemented", message: "EmbeddingGemma2Audio.poolWindows pending Wave 6")
    }
}

/// GPU-placed `EmbeddingGemma 2` vision encoder (`EmbeddingGemma2Vision.mlmodelc` -> `EmbeddingGemma2TextModel`).
public final class EmbeddingGemma2Vision: Sendable {
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndGPU

    public enum Budget: Int, CaseIterable, Codable, Sendable {
        case fast = 70
        case balanced = 140
        case detailed = 280

        public var patches: Int { rawValue * 9 }
    }

    public struct PixelSize: Sendable, Equatable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    public static func targetSize(width: Int, height: Int, budget: Budget) -> PixelSize {
        _ = (width, height, budget)
        return PixelSize(width: 0, height: 0)
    }
}
