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
            registry: Self.mediaRegistry,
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
    fileprivate static var mediaRegistry: DomainRegistry {
        DomainRegistry(descriptors: [
            DomainDescriptor(id: "memos"),
            DomainDescriptor(id: "photos")
        ])
    }

    fileprivate static func makeIngestionService(
        indexURL: URL,
        observedBatchDirs: MediaBox<[URL]>,
        failOnSecondBatch: Bool
    ) -> MediaIngestionService {
        let batchCounter = MediaBox<Int>(0)
        return MediaIngestionService(
            databaseURL: indexURL,
            batchSize: 2,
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
