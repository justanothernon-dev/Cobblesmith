import CryptoKit
import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Modality embedded by `cobble-ml embed-media` into the shared 768-d `EmbeddingGemma 2` vector space.
public typealias SemanticMediaModality = EmbedMediaModality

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
        accountScope: String = SemanticMediaCandidate.defaultAccountScope,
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

    /// The `account_scope` of media domains, which have no accounts.
    public static let defaultAccountScope = "default"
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
    /// The pinned encoder revision of each modality, folded into its media digest.
    public let encoderRevisions: [SemanticMediaModality: String]

    /// The shipped audio and vision encoder revisions.
    public static let pinnedEncoderRevisions: [SemanticMediaModality: String] = [
        .audio: EmbeddingGemma2MediaRevisions.audioRevision,
        .image: EmbeddingGemma2MediaRevisions.visionRevision
    ]

    /// The temporary root each batch's `0700` staging directory is created under.
    public let temporaryRoot: URL

    public init(
        databaseURL: URL = SemanticIndexDatabase.defaultURL(),
        batchSize: Int = MediaIngestionService.defaultBatchSize,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        encoderRevisions: [SemanticMediaModality: String] = MediaIngestionService.pinnedEncoderRevisions,
        stageBatch: @escaping BatchStager,
        embedMediaBatch: @escaping MediaBatchEmbedder
    ) {
        self.databaseURL = databaseURL
        self.encoderRevisions = encoderRevisions
        self.batchSize = min(max(1, batchSize), Self.defaultBatchSize)
        self.temporaryRoot = temporaryRoot
        self.stageBatch = stageBatch
        self.embedMediaBatch = embedMediaBatch
    }

    /// Embeds every candidate whose media changed since it was last indexed and returns how many were stored.
    /// Each batch is staged into its own `0700` directory that is removed before the next batch starts, even
    /// when staging or embedding throws. Only vectors and SHA-256 digests reach the index.
    @discardableResult
    public func ingest(
        candidates: [SemanticMediaCandidate],
        now: Date = Date()
    ) async throws -> Int {
        let processLock = try await SyncProcessLock.acquire(for: databaseURL)
        defer { processLock.release() }
        let pending = try withDatabase { try pending(candidates, in: $0) }
        var stored = 0
        for modality in [SemanticMediaModality.audio, .image] {
            let items = pending.filter { $0.modality == modality }
            var start = 0
            while start < items.count {
                let chunk = Array(items[start..<min(start + batchSize, items.count)])
                start += chunk.count
                stored += try await ingest(chunk, modality: modality)
            }
        }
        if stored > 0 {
            try withDatabase { try $0.setMeta("media_synced_at", SemanticIndexDatabase.timestamp(now)) }
        }
        return stored
    }

    /// The raw SHA-256 digest of a media fingerprint and its modality's encoder revision, so a revision bump
    /// re-embeds only that modality. Neither the media nor its fingerprint is stored.
    func mediaHash(_ candidate: SemanticMediaCandidate) -> Data {
        let revision = encoderRevisions[candidate.modality] ?? ""
        return Data(SHA256.hash(data: Data("\(revision)\u{0}\(candidate.fingerprint)".utf8)))
    }

    private func ingest(_ chunk: [SemanticMediaCandidate], modality: SemanticMediaModality) async throws -> Int {
        let directory = try makeBatchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // An item the stager could not copy out (an iCloud-only recording, say) is left for a later sync.
        let staged = try await stageBatch(chunk, directory).filter { $0.candidate.modality == modality }
        guard !staged.isEmpty else { return 0 }
        let batch = try await embedMediaBatch(modality, staged.map(\.stagedFileURL))
        guard batch.vectors.count == staged.count,
              batch.vectors.allSatisfy({ $0.count == SemanticVectorSpace.dimension }) else {
            throw SmithError(
                code: "search_embedding_invalid",
                message: "The media embedder did not return one \(SemanticVectorSpace.dimension)-dimension vector "
                    + "per file.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        try withDatabase { try store(staged.map(\.candidate), batch: batch, in: $0) }
        return staged.count
    }

    /// An owner-only directory no other user can list or read, unique to one batch.
    private func makeBatchDirectory() throws -> URL {
        let directory = temporaryRoot.appendingPathComponent(
            "cobble-media-batch-\(UUID().uuidString)", isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            return directory
        } catch {
            throw SmithError(
                code: "media_staging_failed",
                message: "Could not create a temporary directory for media embedding: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Check that the temporary directory is writable and has free space."
            )
        }
    }

    /// Candidates that are new, changed, or have no media vector in the index's active vector space. Reads only
    /// the candidates' own digests, in batches of 200 keys.
    private func pending(
        _ candidates: [SemanticMediaCandidate], in database: SemanticIndexDatabase
    ) throws -> [SemanticMediaCandidate] {
        let activeSpace = try database.meta("vector_space_id") ?? ""
        var seen: Set<String> = []
        let unique = candidates.filter { seen.insert($0.itemKey).inserted }
        var current: [String: Data] = [:]
        var start = 0
        while start < unique.count {
            let keys = unique[start..<min(start + 200, unique.count)].map(\.itemKey)
            start += keys.count
            _ = try database.query(
                "SELECT i.item_key, i.media_hash FROM index_items i JOIN index_vectors v "
                    + "ON v.item_key = i.item_key AND v.vector_space_id = ? AND v.modality = 'media' "
                    + "WHERE i.item_key IN (\(SemanticIndexScope.placeholders(keys.count)))",
                [.text(activeSpace)] + keys.map(SmithSQLiteValue.text)
            ) { row in
                if let key = row.string(at: 0) { current[key] = row.data(at: 1) }
            }
        }
        return unique.filter { current[$0.itemKey] != mediaHash($0) }
    }

    /// Writes one embedded batch in a single transaction. An item that already has a text vector keeps its text
    /// `content_hash`; a media-only item takes the media digest as its `content_hash`.
    private func store(
        _ items: [SemanticMediaCandidate], batch: EmbeddedTextBatch, in database: SemanticIndexDatabase
    ) throws {
        let space = SemanticVectorSpace.id(modelRevision: batch.modelID)
        try database.transaction {
            try database.adoptVectorSpace(space)
            for (item, vector) in zip(items, batch.vectors) {
                let hash = SmithSQLiteValue.blob(mediaHash(item))
                try database.run(
                    "INSERT INTO index_items "
                        + "(item_key, domain, account_scope, source_id, updated_at, content_hash, media_hash) "
                        + "VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(item_key) DO UPDATE SET "
                        + "updated_at = MAX(index_items.updated_at, excluded.updated_at), "
                        + "media_hash = excluded.media_hash, content_hash = CASE WHEN EXISTS ("
                        + "SELECT 1 FROM index_vectors t WHERE t.item_key = excluded.item_key AND t.modality = 'text'"
                        + ") THEN index_items.content_hash ELSE excluded.content_hash END",
                    [
                        .text(item.itemKey), .text(item.domain.rawValue), .text(item.accountScope),
                        .text(item.sourceID), .integer(item.updatedAt), hash, hash
                    ]
                )
                try database.run(
                    "DELETE FROM index_vectors WHERE item_key = ? AND modality = 'media'", [.text(item.itemKey)]
                )
                try database.run(
                    "INSERT INTO index_vectors (item_key, vector_space_id, modality, vec_768) "
                        + "VALUES (?, ?, 'media', ?)",
                    [
                        .text(item.itemKey), .text(space),
                        .blob(VectorScorer.encodeFloat32Blob(VectorScorer.l2Normalized(vector)))
                    ]
                )
            }
        }
    }

    private func withDatabase<T>(_ body: (SemanticIndexDatabase) throws -> T) throws -> T {
        try body(SemanticIndexDatabase(url: databaseURL, allowSchemaReset: false))
    }
}
