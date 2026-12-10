@testable import CobbleMLRuntime
import CoreML
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("SigLIP 2 GPU Scoring and Text Tower Unload")
struct SigLIP2ScoringUnitTests {
    @Test func incompatibleTowerDimensionsFail() throws {
        let failure = #expect(throws: SmithError.self) { try SigLIP2CoreMLTowerLoader.dotProduct([1], [1, 2]) }
        #expect(failure?.code == "photo_scoring_failed")
        #expect(try SigLIP2CoreMLTowerLoader.dotProduct([1, 2], [2, 3]) == 8)
    }

    @Test("S-13: SigLIP2PhotoScorer pins .cpuAndGPU, unloads text tower before image scoring, and filters threshold")
    func siglip2PinsCPUAndGPUAndUnloadsTextTowerBeforeImageScoring() async throws {
        #expect(SigLIP2PhotoScorer.preferredComputeUnits == .cpuAndGPU)

        let events = EventLog()
        let scorer = SigLIP2PhotoScorer {
            StubSigLIP2TowerLoader(events: events)
        }

        let inputs = [
            PhotoPreviewScoreInput(mediaAssetId: "asset-1", previewPath: "/tmp/p1.jpg", degraded: false),
            PhotoPreviewScoreInput(mediaAssetId: "asset-2", previewPath: "/tmp/p2.jpg", degraded: true)
        ]
        let items = try await scorer.score(
            inputs: inputs,
            labels: ["receipt", "whiteboard", "blurry"],
            threshold: 0.5
        )

        #expect(events.items == ["embed_labels", "unload_text_tower", "score_images"])
        #expect(items.count == 2)
        #expect(items[0].mediaAssetId == "asset-1")
        #expect(items[0].label == "receipt")
        #expect(items[0].degraded == nil)
        #expect(items[1].mediaAssetId == "asset-2")
        #expect(items[1].degraded == true)
        let expectedHash = PhotoLabelScoreItem.computeLabelSetHash(labels: ["receipt", "whiteboard", "blurry"])
        #expect(items.allSatisfy { $0.labelSetHash == expectedHash && $0.modelRevision == "524a5a7d" })
    }
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var items: [String] {
        lock.withLock { storage }
    }

    func record(_ event: String) {
        lock.withLock { storage.append(event) }
    }
}

private struct StubSigLIP2TowerLoader: SigLIP2TowerLoader {
    let events: EventLog
    var modelRevision: String { "524a5a7d" }
    var computeUnits: MLComputeUnits { .cpuAndGPU }

    func embedLabels(_ labels: [String]) async throws -> [[Float]] {
        events.record("embed_labels")
        return labels.map { _ in [1.0, 0.0] }
    }

    func unloadTextTower() async {
        events.record("unload_text_tower")
    }

    func scoreImages(
        _ inputs: [PhotoPreviewScoreInput],
        labels: [String],
        labelEmbeddings: [[Float]]
    ) async throws -> [SigLIP2RawImageScore] {
        _ = (labels, labelEmbeddings)
        events.record("score_images")
        return [
            SigLIP2RawImageScore(
                mediaAssetId: inputs[0].mediaAssetId,
                label: "receipt",
                score: 0.91,
                degraded: inputs[0].degraded
            ),
            SigLIP2RawImageScore(
                mediaAssetId: inputs[0].mediaAssetId,
                label: "blurry",
                score: 0.12,
                degraded: inputs[0].degraded
            ),
            SigLIP2RawImageScore(
                mediaAssetId: inputs[1].mediaAssetId,
                label: "whiteboard",
                score: 0.77,
                degraded: inputs[1].degraded
            )
        ]
    }
}
