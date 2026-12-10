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
        let labels = try Self.validated(labels)
        guard !inputs.isEmpty else { return [] }
        return try await session(labels: labels, threshold: threshold).scoreBatch(inputs)
    }

    /// Loads the model once for a run of batches: embeds the label set on the text tower, releases that
    /// tower, and returns a session whose batches all share the one image tower.
    public func session(labels: [String], threshold: Double = 0.0) async throws -> SigLIP2ScoringSession {
        let labels = try Self.validated(labels)
        let loader = try await makeTowerLoader()
        let labelEmbeddings: [[Float]]
        do {
            labelEmbeddings = try await loader.embedLabels(labels)
        } catch {
            await loader.unloadTextTower()
            throw error
        }
        await loader.unloadTextTower()
        return SigLIP2ScoringSession(
            loader: loader, labels: labels, labelEmbeddings: labelEmbeddings, threshold: threshold
        )
    }

    private static func validated(_ labels: [String]) throws -> [String] {
        let labels = PhotoScoreLabels.normalized(labels)
        guard !labels.isEmpty else {
            throw SmithError(
                code: "usage_error", message: "Pass at least one non-empty label to score.", exitCode: .usageError
            )
        }
        return labels
    }
}

/// A loaded SigLIP 2 model with its label set already embedded. Every `scoreBatch` reuses the same image
/// tower, which loads on the first batch and stays in memory until the session is released.
public struct SigLIP2ScoringSession: Sendable {
    private let loader: any SigLIP2TowerLoader
    private let labels: [String]
    private let labelEmbeddings: [[Float]]
    private let labelSetHash: String
    private let threshold: Double

    fileprivate init(
        loader: any SigLIP2TowerLoader, labels: [String], labelEmbeddings: [[Float]], threshold: Double
    ) {
        self.loader = loader
        self.labels = labels
        self.labelEmbeddings = labelEmbeddings
        self.labelSetHash = PhotoLabelScoreItem.computeLabelSetHash(labels: labels)
        self.threshold = threshold
    }

    public func scoreBatch(_ inputs: [PhotoPreviewScoreInput]) async throws -> [PhotoLabelScoreItem] {
        guard !inputs.isEmpty else { return [] }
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

    /// Serves newline-delimited `PhotosScoreRequest` lines until `nextLine` returns `nil`, writing one
    /// newline-terminated `PhotosScoreBatchReply` line per request. The first failure ends the stream.
    public func serve(nextLine: () -> String?, write: (Data) throws -> Void) async throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        while let line = nextLine() {
            guard !line.allSatisfy(\.isWhitespace) else { continue }
            guard let request = try? decoder.decode(PhotosScoreRequest.self, from: Data(line.utf8)) else {
                throw SmithError(
                    code: "invalid_score_request",
                    message: "Expected one JSON object with an inputs array of preview files per line.",
                    exitCode: .usageError
                )
            }
            let reply = PhotosScoreBatchReply(results: try await scoreBatch(request.inputs))
            try write(try encoder.encode(reply) + Data("\n".utf8))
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
