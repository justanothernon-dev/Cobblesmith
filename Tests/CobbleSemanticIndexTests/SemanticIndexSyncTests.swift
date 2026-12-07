import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Semantic Index incremental sync")
struct SemanticIndexSyncTests {
    @Test("A repeat sync embeds only changed items, in batches of at most 128, and tombstones vanished ones")
    func repeatSyncEmbedsOnlyChangesAndTombstonesVanishedItems() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-sync-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        let source = Recorder(memos: (1...140).map { "memo-\($0)" })
        let service = SemanticIndexSyncService(
            databaseURL: indexURL,
            fetchDocuments: { _, _ in source.documents() },
            embedTexts: { texts in
                source.recordBatch(texts.count)
                return EmbeddedTextBatch(
                    modelID: "sample-model-rev1",
                    vectors: texts.map { _ in [Float](repeating: 0.5, count: 768) },
                    promptTokens: texts.count
                )
            }
        )

        let first = try await service.sync(requestedDomains: [.memos])
        #expect(first.domainCounts == ["memos": 140])
        #expect(first.totalVectors == 140)
        #expect(first.vectorSpaceId == SemanticVectorSpace.id(modelRevision: "sample-model-rev1"))
        #expect(source.batches() == [128, 12])

        // Nothing changed: no text reaches the embedder again.
        _ = try await service.sync(requestedDomains: [.memos])
        #expect(source.batches() == [128, 12])

        // One recording changes and one disappears from the source.
        source.change(edited: "memo-1", removed: "memo-140")
        let third = try await service.sync(requestedDomains: [.memos])
        #expect(source.batches() == [128, 12, 1])
        #expect(third.domainCounts == ["memos": 139])
        #expect(third.totalVectors == 139)
        #expect(third.syncedAt != nil)
    }

    @Test("A different model revision is refused until the index is rebuilt")
    func differentModelRevisionNeedsARebuild() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-sync-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let indexURL = dir.appendingPathComponent("semantic-index.sqlite")
        func service(model: String, text: String) -> SemanticIndexSyncService {
            SemanticIndexSyncService(
                databaseURL: indexURL,
                fetchDocuments: { _, _ in
                    [SemanticSourceDocument(domain: .memos, sourceID: "memo-1", updatedAt: 1, text: text)]
                },
                embedTexts: { texts in
                    EmbeddedTextBatch(
                        modelID: model,
                        vectors: texts.map { _ in [Float](repeating: 0.5, count: 768) },
                        promptTokens: 1
                    )
                }
            )
        }
        _ = try await service(model: "sample-model-rev1", text: "first").sync(requestedDomains: [.memos])
        let mismatch = await #expect(throws: SmithError.self) {
            _ = try await service(model: "sample-model-rev2", text: "second").sync(requestedDomains: [.memos])
        }
        #expect(mismatch?.code == "search_index_vector_space_mismatch")

        let rebuilt = try await service(model: "sample-model-rev2", text: "second")
            .sync(requestedDomains: [.memos], rebuildFirst: true)
        #expect(rebuilt.vectorSpaceId == SemanticVectorSpace.id(modelRevision: "sample-model-rev2"))
        #expect(rebuilt.totalVectors == 1)
    }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var memos: [String]
    private var edited: Set<String> = []
    private var batchSizes: [Int] = []

    init(memos: [String]) { self.memos = memos }

    func documents() -> [SemanticSourceDocument] {
        lock.withLock {
            memos.map { id in
                SemanticSourceDocument(
                    domain: .memos, sourceID: id, updatedAt: 1, title: id,
                    text: edited.contains(id) ? "edited recording" : "sample recording"
                )
            }
        }
    }

    func recordBatch(_ size: Int) { lock.withLock { batchSizes.append(size) } }
    func batches() -> [Int] { lock.withLock { batchSizes } }

    func change(edited id: String, removed: String) {
        lock.withLock {
            edited.insert(id)
            memos.removeAll { $0 == removed }
        }
    }
}
