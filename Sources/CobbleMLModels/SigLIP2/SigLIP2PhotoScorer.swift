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

/// Scores Media Asset previews against a label set with SigLIP 2 Base-256 on the GPU. The label set is
/// embedded once on the text tower, which is released before any preview reaches the image tower.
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
        let labels = PhotoScoreLabels.normalized(labels)
        guard !labels.isEmpty else {
            throw SmithError(
                code: "usage_error", message: "Pass at least one non-empty label to score.", exitCode: .usageError
            )
        }
        guard !inputs.isEmpty else { return [] }
        let labelSetHash = PhotoLabelScoreItem.computeLabelSetHash(labels: labels)
        let loader = try await makeTowerLoader()
        let labelEmbeddings: [[Float]]
        do {
            labelEmbeddings = try await loader.embedLabels(labels)
        } catch {
            await loader.unloadTextTower()
            throw error
        }
        await loader.unloadTextTower()
        let raw = try await loader.scoreImages(inputs, labels: labels, labelEmbeddings: labelEmbeddings)
        return raw.filter { $0.score >= threshold }.map { score in
            PhotoLabelScoreItem(
                mediaAssetId: score.mediaAssetId,
                label: score.label,
                score: score.score,
                degraded: score.degraded ? true : nil,
                modelRevision: loader.modelRevision,
                labelSetHash: labelSetHash
            )
        }
    }
}

public extension SigLIP2PhotoScorer {
    /// SigLIP 2 Base-256 from the model cache. With `offline` a model that is not cached fails with
    /// `model_not_cached` instead of downloading.
    static func live(cache: ModelCacheManager = ModelCacheManager(), offline: Bool = false) -> SigLIP2PhotoScorer {
        SigLIP2PhotoScorer { try await SigLIP2CoreMLTowerLoader.load(cache: cache, offline: offline) }
    }
}
