import CobbleSemanticIndex
import Darwin
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Opt-In Multimodal Audio and Vision Semantic Index Ingestion")
struct MultimodalIngestionTests {
    @Test("Stages 0700 media batches, indexes shared-space vectors with zero plaintext, and cleans up on error")
    func multimodalIngestionIndexesSharedSpaceAndCleansTempDirs() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-mm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let indexURL = rootDir.appendingPathComponent("semantic-index.sqlite")
        let observedBatchDirs = MediaBox<[URL]>([])
        let ingestion = Self.makeIngestionService(
            indexURL: indexURL,
            observedBatchDirs: observedBatchDirs,
            failOnSecondBatch: false
        )

        let candidates = [
            SemanticMediaCandidate(
                domain: .memos,
                sourceID: "memo-audio-1",
                updatedAt: 1_796_645_000,
                modality: .audio,
                fingerprint: "memo-audio-1:1796645000:48000"
            ),
            SemanticMediaCandidate(
                domain: .photos,
                sourceID: "photo-vision-1",
                updatedAt: 1_796_645_100,
                modality: .image,
                fingerprint: "photo-vision-1:1796645100"
            )
        ]
        let count = try await ingestion.ingest(candidates: candidates, now: Date(timeIntervalSince1970: 1_796_646_000))
        #expect(count == 2)
        for dir in observedBatchDirs.snapshot() {
            #expect(!FileManager.default.fileExists(atPath: dir.path), "Batch temp dir leaked: \(dir.path)")
        }

        let rawSQLite = try Data(contentsOf: indexURL)
        #expect(rawSQLite.range(of: Data("CANARY-RAW-AUDIO-BYTES".utf8)) == nil)
        #expect(rawSQLite.range(of: Data("CANARY-RAW-JPEG-BYTES".utf8)) == nil)

        let queryService = Self.makeMediaQueryService(indexURL: indexURL)
        let page = try await queryService.search(
            query: "handwritten whiteboard sketch",
            requestedDomains: [.memos, .photos],
            now: Date(timeIntervalSince1970: 1_796_646_100)
        )
        #expect(page.results.first?.id == "photo-vision-1")
        #expect(page.results.count == 2)
    }

    @Test("Cleans up 0700 batch staging directories even when media embedding throws")
    func cleansUpStagingDirectoryWhenEmbedderThrows() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-mm-err-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let observedBatchDirs = MediaBox<[URL]>([])
        let failingIngestion = Self.makeIngestionService(
            indexURL: rootDir.appendingPathComponent("semantic-index.sqlite"),
            observedBatchDirs: observedBatchDirs,
            failOnSecondBatch: true
        )
        let candidates = (0..<3).map { idx in
            SemanticMediaCandidate(
                domain: .photos,
                sourceID: "photo-\(idx)",
                updatedAt: 1_796_645_000 + Int64(idx),
                modality: .image,
                fingerprint: "fp-\(idx)"
            )
        }

        await #expect(throws: SmithError.self) {
            _ = try await failingIngestion.ingest(candidates: candidates)
        }
        #expect(!observedBatchDirs.snapshot().isEmpty)
        for dir in observedBatchDirs.snapshot() {
            #expect(!FileManager.default.fileExists(atPath: dir.path), "Failed batch leaked dir: \(dir.path)")
        }
    }
}

extension MultimodalIngestionTests {
    @Test("Bumping one encoder revision re-embeds only that modality and keeps the shared vector space")
    func encoderRevisionBumpReembedsOnlyThatModality() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-mm-rev-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let indexURL = rootDir.appendingPathComponent("semantic-index.sqlite")
        #expect(MediaIngestionService.pinnedEncoderRevisions == [
            .audio: EmbeddingGemma2MediaRevisions.audioRevision, .image: EmbeddingGemma2MediaRevisions.visionRevision
        ])
        let candidates = [(SearchDomainKind.memos, "memo-1", SemanticMediaModality.audio), (.photos, "photo-1", .image)]
            .map { SemanticMediaCandidate(domain: $0, sourceID: $1, updatedAt: 1, modality: $2, fingerprint: $1) }
        let embedded = MediaBox<[SemanticMediaModality]>([])
        func service(revisions: [SemanticMediaModality: String]) -> MediaIngestionService {
            Self.makeIngestionService(
                indexURL: indexURL, observedBatchDirs: MediaBox([]), failOnSecondBatch: false,
                encoderRevisions: revisions, embedded: embedded
            )
        }
        let pinned = MediaIngestionService.pinnedEncoderRevisions
        #expect(try await service(revisions: pinned).ingest(candidates: candidates) == 2)
        let space = try SemanticIndexDatabase.inspectStatus(at: indexURL).vectorSpaceId
        #expect(try await service(revisions: pinned).ingest(candidates: candidates) == 0)

        embedded.withValue { $0 = [] }
        var bumped = pinned
        bumped[.image] = "next-vision-revision"
        #expect(try await service(revisions: bumped).ingest(candidates: candidates) == 1)
        #expect(embedded.snapshot() == [.image])
        let status = try SemanticIndexDatabase.inspectStatus(at: indexURL)
        #expect(status.vectorSpaceId == space)
        #expect(status.totalVectors == 2)
    }

    @Test("Media digests are read for the candidates only, across several key batches")
    func mediaDigestsAreReadPerCandidateBatch() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-mm-keys-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let indexURL = rootDir.appendingPathComponent("semantic-index.sqlite")
        let ingestion = Self.makeIngestionService(
            indexURL: indexURL, observedBatchDirs: MediaBox([]), failOnSecondBatch: false
        )
        let candidates = (0..<250).map { index in
            SemanticMediaCandidate(
                domain: .photos, sourceID: "photo-\(index)", updatedAt: 1, modality: .image, fingerprint: "fp-\(index)"
            )
        }
        #expect(try await ingestion.ingest(candidates: candidates) == 250)
        #expect(try await ingestion.ingest(candidates: candidates) == 0)
        let changed = SemanticMediaCandidate(
            domain: .photos, sourceID: "photo-249", updatedAt: 2, modality: .image, fingerprint: "fp-changed"
        )
        #expect(try await ingestion.ingest(candidates: Array(candidates.prefix(5)) + [changed]) == 1)
    }

    fileprivate static func makeIngestionService(
        indexURL: URL,
        observedBatchDirs: MediaBox<[URL]>,
        failOnSecondBatch: Bool,
        encoderRevisions: [SemanticMediaModality: String] = MediaIngestionService.pinnedEncoderRevisions,
        embedded: MediaBox<[SemanticMediaModality]>? = nil
    ) -> MediaIngestionService {
        let batchCounter = MediaBox<Int>(0)
        return MediaIngestionService(
            databaseURL: indexURL,
            batchSize: 2,
            encoderRevisions: encoderRevisions,
            stageBatch: { batch, tempDir in
                observedBatchDirs.withValue { $0.append(tempDir) }
                var info = stat()
                #expect(stat(tempDir.path, &info) == 0)
                #expect((info.st_mode & 0o777) == 0o700)
                return try batch.map { item in
                    let ext = item.modality == .audio ? "wav" : "jpg"
                    let fileURL = tempDir.appendingPathComponent("\(item.sourceID).\(ext)")
                    let payload = item.modality == .audio ? "CANARY-RAW-AUDIO-BYTES" : "CANARY-RAW-JPEG-BYTES"
                    try Data(payload.utf8).write(to: fileURL)
                    return StagedSemanticMedia(candidate: item, stagedFileURL: fileURL)
                }
            },
            embedMediaBatch: { modality, urls in
                let callNumber = batchCounter.withValue { count -> Int in
                    count += 1
                    return count
                }
                embedded?.withValue { $0.append(modality) }
                if failOnSecondBatch && callNumber >= 2 {
                    throw SmithError(code: "embed_media_failed", message: "Synthetic media embedder failure")
                }
                let vectors = urls.map { _ -> [Float] in
                    var vec = [Float](repeating: 0, count: 768)
                    vec[modality == .image ? 0 : 1] = 1.0
                    return vec
                }
                return EmbeddedTextBatch(
                    modelID: "embeddinggemma-2-coreml-70fcf18f",
                    vectors: vectors,
                    promptTokens: urls.count * 70
                )
            }
        )
    }

    fileprivate static func makeMediaQueryService(indexURL: URL) -> SemanticIndexQueryService {
        SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in
                EmbeddedTextBatch(
                    modelID: "embeddinggemma-2-coreml-70fcf18f",
                    vectors: [[0.95, 0.25] + [Float](repeating: 0, count: 766)],
                    promptTokens: 6
                )
            },
            hydrate: { candidate in
                .found(.object([
                    "id": .string(candidate.sourceID),
                    "domain": .string(candidate.domain.rawValue)
                ]))
            }
        )
    }
}

private final class MediaBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initial: Value) {
        self.storage = initial
    }

    func withValue<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }

    func snapshot() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
