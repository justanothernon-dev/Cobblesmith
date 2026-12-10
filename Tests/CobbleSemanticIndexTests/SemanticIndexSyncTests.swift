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

extension SemanticIndexSyncTests {
    @Test("A source failure after a buffered page keeps committed pages, drops the buffered one, and defers the slice")
    func producerFailureAfterBufferedPage() async throws {
        try await Self.withIndex { url in
            @Sendable func event(_ id: String) -> SemanticSourceDocument {
                SemanticSourceDocument(domain: .calendar, sourceID: id, updatedAt: 1, text: "text of \(id)")
            }
            let seeded = Date(timeIntervalSince1970: 1_000)
            _ = try await SemanticIndexSyncService(
                databaseURL: url, fetchDocuments: { _, _ in [event("old")] }, embedTexts: Self.embed
            ).sync(requestedDomains: [.calendar], now: seeded)

            let gate = Gate()
            let failing = SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { _, _ in
                    SemanticSlicePlan(
                        streamPages: { consume in
                            try await consume([event("first")])
                            try await consume([event("buffered")])
                            await gate.wait()
                            throw SourceReadFailure.interrupted
                        },
                        activeSourceIDs: { ["first", "buffered"] }
                    )
                },
                embedTexts: { texts in
                    if texts.contains(where: { $0.contains("buffered") }) {
                        await gate.open()
                        // Ignores cancellation, so only the source-failure check stops this page's commit.
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    return try await Self.embed(texts)
                }
            )
            await #expect(throws: SourceReadFailure.self) {
                _ = try await failing.sync(requestedDomains: [.calendar], now: Date(timeIntervalSince1970: 2_000))
            }
            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .calendar, at: url)
            #expect(Set(indexed.keys) == ["old", "first"])
            let watermark = try SemanticIndexDatabase.readMetaValue("synced_at:calendar", at: url)
            #expect(watermark == ISO8601DateFormatter().string(from: seeded))
        }
    }

    @Test("An embedding failure cancels a source blocked one page ahead instead of reading on")
    func consumerFailureCancelsBlockedProducer() async throws {
        try await Self.withIndex { url in
            let produced = Recorder(memos: [])
            let service = SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { _, _ in
                    SemanticSlicePlan(streamPages: { consume in
                        for index in 0..<10_000 {
                            produced.recordBatch(index)
                            try await consume([SemanticSourceDocument(
                                domain: .calendar, sourceID: "event-\(index)", updatedAt: 1, text: "Event \(index)"
                            )])
                        }
                    })
                },
                embedTexts: { _ in throw SourceReadFailure.embedderFailed }
            )
            await #expect(throws: SourceReadFailure.self) { _ = try await service.sync(requestedDomains: [.calendar]) }
            #expect(produced.batches().count <= 4)
            let status = try SemanticIndexDatabase.inspectStatus(at: url)
            #expect(status.totalVectors == 0)
        }
    }

    @Test("Cancellation after the producer finishes stops the buffered page from committing or publishing a cursor")
    func cancellationAfterProducerFinishesDoesNotPublishCursor() async throws {
        try await Self.withIndex { url in
            let seeded = Date(timeIntervalSince1970: 1_000)
            @Sendable func event(_ id: String) -> SemanticSourceDocument {
                SemanticSourceDocument(domain: .calendar, sourceID: id, updatedAt: 1, text: "Event \(id)")
            }
            let initial = SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { _, _ in
                    SemanticSlicePlan(
                        streamPages: { try await $0([event("old")]) },
                        activeSourceIDs: { ["old"] }
                    )
                },
                embedTexts: Self.embed
            )
            _ = try await initial.sync(requestedDomains: [.calendar], now: seeded)

            let producerDone = Gate()
            let embedStarted = Gate()
            let service = SemanticIndexSyncService(
                databaseURL: url,
                planSlice: { _, _ in
                    SemanticSlicePlan(
                        streamPages: { consume in
                            try await consume([event("fresh")])
                            await producerDone.open()
                        },
                        activeSourceIDs: { ["fresh"] }
                    )
                },
                embedTexts: { texts in
                    await producerDone.wait()
                    await embedStarted.open()
                    try? await Task.sleep(for: .milliseconds(150))
                    return try await Self.embed(texts)
                }
            )
            let task = Task {
                try await service.sync(requestedDomains: [.calendar], now: Date(timeIntervalSince1970: 2_000))
            }
            await embedStarted.wait()
            task.cancel()
            await #expect(throws: CancellationError.self) { _ = try await task.value }
            let indexed = try SemanticIndexDatabase.readIndexedTextTimestamps(domain: .calendar, at: url)
            #expect(Set(indexed.keys) == ["old"])
            let watermark = try SemanticIndexDatabase.readMetaValue("synced_at:calendar", at: url)
            #expect(watermark == ISO8601DateFormatter().string(from: seeded))
        }
    }

    static func embed(_ texts: [String]) async throws -> EmbeddedTextBatch {
        EmbeddedTextBatch(
            modelID: "sample-model-rev1", vectors: texts.map { _ in [Float](repeating: 0.5, count: 768) },
            promptTokens: texts.count
        )
    }

    static func withIndex(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-sync-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir.appendingPathComponent("semantic-index.sqlite"))
    }
}

private enum SourceReadFailure: Error { case interrupted, embedderFailed }

/// Lets the source hold its failure until the embedder has started on the buffered page.
private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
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
