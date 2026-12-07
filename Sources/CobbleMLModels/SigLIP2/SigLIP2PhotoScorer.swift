import CoreML
import Foundation
import SmithCore
import SmithMLContract

public struct SigLIP2RawImageScore: Sendable, Equatable {
    public let mediaAssetId: String
    public let label: String
    public let score: Double
    public let degraded: Bool

    public init(mediaAssetId: String, label: String, score: Double, degraded: Bool) {
        self.mediaAssetId = mediaAssetId
        self.label = label
        self.score = score
        self.degraded = degraded
    }
}

public protocol SigLIP2TowerLoader: Sendable {
    var modelRevision: String { get }
    var computeUnits: MLComputeUnits { get }
    func embedLabels(_ labels: [String]) async throws -> [[Float]]
    func unloadTextTower() async
    func scoreImages(
        _ inputs: [PhotoPreviewScoreInput],
        labels: [String],
        labelEmbeddings: [[Float]]
    ) async throws -> [SigLIP2RawImageScore]
}

public struct SigLIP2PhotoScorer: Sendable {
    public static let preferredComputeUnits: MLComputeUnits = .cpuAndGPU
    private let makeTowerLoader: @Sendable () async throws -> any SigLIP2TowerLoader

    public init(makeTowerLoader: @escaping @Sendable () async throws -> any SigLIP2TowerLoader) {
        self.makeTowerLoader = makeTowerLoader
    }

    public func score(
        inputs: [PhotoPreviewScoreInput],
        labels: [String],
        threshold: Double = 0.0
    ) async throws -> [PhotoLabelScoreItem] {
        _ = (makeTowerLoader, inputs, labels, threshold)
        throw SmithError(code: "not_implemented", message: "SigLIP2PhotoScorer.score pending Slice 6")
    }
}
