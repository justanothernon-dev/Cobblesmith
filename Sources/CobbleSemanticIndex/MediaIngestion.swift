import Foundation
import SmithCore
import SmithMLContract

/// Modality embedded by `cobble-ml embed-media` into the shared 768-d `EmbeddingGemma 2` vector space.
public enum SemanticMediaModality: String, Codable, Sendable, Equatable {
    case audio
    case image
}

/// Opt-in media item queued for multimodal embedding into `SemanticIndexDatabase`.
public struct SemanticMediaCandidate: Sendable, Equatable {
    public let domain: SearchDomainKind
    public let accountScope: String
    public let sourceID: String
    public let updatedAt: Int64
    public let modality: SemanticMediaModality
    public let fingerprint: String

    public init(
        domain: SearchDomainKind,
        accountScope: String = "default",
        sourceID: String,
        updatedAt: Int64,
        modality: SemanticMediaModality,
        fingerprint: String
    ) {
        self.domain = domain
        self.accountScope = accountScope
        self.sourceID = sourceID
        self.updatedAt = updatedAt
        self.modality = modality
        self.fingerprint = fingerprint
    }

    public var itemKey: String {
        "\(domain.rawValue):\(accountScope):\(sourceID)"
    }
}

/// One media item staged inside an ephemeral `0700` batch directory for `cobble-ml embed-media`.
public struct StagedSemanticMedia: Sendable, Equatable {
    public let candidate: SemanticMediaCandidate
    public let stagedFileURL: URL

    public init(candidate: SemanticMediaCandidate, stagedFileURL: URL) {
        self.candidate = candidate
        self.stagedFileURL = stagedFileURL
    }
}

/// Zero-ML multimodal media ingestion coordinator: stages bounded batches (`<= 32`) into `0700` temp directories,
/// calls `cobble-ml embed-media`, writes 768-d vectors to `SemanticIndexDatabase`, and deletes temp directories.
public struct MediaIngestionService: Sendable {
    public static let defaultBatchSize = 32

    public typealias BatchStager =
        @Sendable ([SemanticMediaCandidate], URL) async throws -> [StagedSemanticMedia]
    public typealias MediaBatchEmbedder =
        @Sendable (SemanticMediaModality, [URL]) async throws -> EmbeddedTextBatch

    public let databaseURL: URL
    public let batchSize: Int
    public let stageBatch: BatchStager
    public let embedMediaBatch: MediaBatchEmbedder

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        batchSize: Int = MediaIngestionService.defaultBatchSize,
        stageBatch: @escaping BatchStager,
        embedMediaBatch: @escaping MediaBatchEmbedder
    ) {
        self.databaseURL = databaseURL
        self.batchSize = max(1, batchSize)
        self.stageBatch = stageBatch
        self.embedMediaBatch = embedMediaBatch
    }

    @discardableResult
    public func ingest(
        candidates: [SemanticMediaCandidate],
        now: Date = Date()
    ) async throws -> Int {
        _ = (candidates, now)
        throw SmithError(code: "not_implemented", message: "MediaIngestionService.ingest pending Wave 6")
    }
}
