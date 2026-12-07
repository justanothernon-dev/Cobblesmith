import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Semantic Index text and media vectors of one item")
struct MediaTextCombinationTests {
    @Test("Text sync keeps media-only items, neither side re-embeds the other, and search pools both vectors")
    func textAndMediaVectorsCoexistAndPool() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-mix-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let model = "sample-model-rev1"
        let textCalls = Counter()

        let textSync = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { _, _ in
                [SemanticSourceDocument(domain: .memos, sourceID: "memo-1", updatedAt: 1, text: "standup notes")]
            },
            embedTexts: { texts in
                textCalls.add(texts.count)
                return EmbeddedTextBatch(modelID: model, vectors: texts.map { _ in Self.axis(2) }, promptTokens: 1)
            }
        )
        let media = Self.mediaService(indexURL: indexURL, temporaryRoot: dir, model: model)
        let candidates = ["memo-1", "memo-2"].map {
            SemanticMediaCandidate(domain: .memos, sourceID: $0, updatedAt: 2, modality: .audio, fingerprint: "\($0):2")
        }

        _ = try await textSync.sync(requestedDomains: [.memos])
        #expect(try await media.ingest(candidates: candidates) == 2)
        let resynced = try await textSync.sync(requestedDomains: [.memos])
        #expect(textCalls.value == 1)
        #expect(resynced.domainCounts == ["memos": 2])
        #expect(resynced.totalVectors == 3)
        #expect(try await media.ingest(candidates: candidates) == 0)

        let pooled = try await Self.search(indexURL, query: Self.axis(0))
        #expect(pooled.first?.id == "memo-1")
        #expect(abs((pooled.first?.score ?? 0) - 0.5.squareRoot()) < 1e-5)
        let mediaOnly = try await Self.search(indexURL, query: Self.axis(1))
        #expect(mediaOnly.first?.id == "memo-2")
        #expect(abs((mediaOnly.first?.score ?? 0) - 1) < 1e-5)
    }

    /// Stages a placeholder file per item; memo-1's media lies on axis 0 and every other item's on axis 1.
    private static func mediaService(indexURL: URL, temporaryRoot: URL, model: String) -> MediaIngestionService {
        MediaIngestionService(
            databaseURL: indexURL,
            temporaryRoot: temporaryRoot,
            stageBatch: { batch, directory in
                try batch.map { item in
                    let file = directory.appendingPathComponent("\(item.sourceID).m4a")
                    try Data("synthetic".utf8).write(to: file)
                    return StagedSemanticMedia(candidate: item, stagedFileURL: file)
                }
            },
            embedMediaBatch: { _, files in
                EmbeddedTextBatch(
                    modelID: model,
                    vectors: files.map { $0.lastPathComponent.hasPrefix("memo-1") ? axis(0) : axis(1) },
                    promptTokens: files.count
                )
            }
        )
    }

    private static func axis(_ index: Int) -> [Float] {
        var vector = [Float](repeating: 0, count: 768)
        vector[index] = 1
        return vector
    }

    private static func search(_ indexURL: URL, query: [Float]) async throws -> [SearchResultItem] {
        try await SemanticIndexQueryService(
            databaseURL: indexURL,
            embedQuery: { _ in EmbeddedTextBatch(modelID: "sample-model-rev1", vectors: [query], promptTokens: 1) },
            hydrate: { .found(.object(["id": .string($0.sourceID)])) }
        ).search(query: "anything", requestedDomains: [.memos]).results
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0

    var value: Int { lock.withLock { total } }

    func add(_ count: Int) { lock.withLock { total += count } }
}
