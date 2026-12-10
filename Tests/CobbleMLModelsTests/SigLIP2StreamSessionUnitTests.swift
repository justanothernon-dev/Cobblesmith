import CobbleMLRuntime
import CoreML
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("SigLIP 2 streaming session: one label embedding and one image tower across batches")
struct SigLIP2StreamSessionUnitTests {
    @Test("S-05: 70 previews in 3 streamed batches embed labels once and reuse one tower loader")
    func threeStreamedBatchesLoadOnce() async throws {
        let counter = StreamLoadCounter()
        let scorer = SigLIP2PhotoScorer {
            counter.record("load")
            return CountingTowerLoader(counter: counter)
        }
        let inputs = (1...70).map {
            PhotoPreviewScoreInput(mediaAssetId: "ASSET-\($0)", previewPath: "/tmp/preview-\($0).jpg")
        }
        var lines = try stride(from: 0, to: inputs.count, by: 32).map { start in
            let batch = Array(inputs[start..<min(start + 32, inputs.count)])
            return String(bytes: try JSONEncoder().encode(PhotosScoreRequest(inputs: batch)), encoding: .utf8)
        }
        lines.insert("", at: 1)
        var written: [Data] = []

        let session = try await scorer.session(labels: ["receipt", "document"], threshold: 0.5)
        var remaining = lines[...]
        try await session.serve(nextLine: { remaining.popFirst() ?? nil }, write: { written.append($0) })

        #expect(counter.events == ["load", "embed_labels", "unload_text_tower", "score:32", "score:32", "score:6"])
        #expect(written.count == 3)
        let newline = UInt8(ascii: "\n")
        #expect(written.allSatisfy { $0.last == newline && !$0.dropLast().contains(newline) })
        let replies = try written.map { try JSONDecoder().decode(PhotosScoreBatchReply.self, from: $0) }
        #expect(replies.map(\.results.count) == [32, 32, 6])
        #expect(replies.flatMap(\.results).map(\.mediaAssetId) == inputs.map(\.mediaAssetId))
        #expect(replies.flatMap(\.results).allSatisfy { $0.label == "receipt" })
    }

    @Test("S-05: a malformed request line ends the stream with invalid_score_request")
    func malformedLineEndsTheStream() async throws {
        let counter = StreamLoadCounter()
        let session = try await SigLIP2PhotoScorer { CountingTowerLoader(counter: counter) }
            .session(labels: ["receipt"])
        var remaining = ["not json", #"{"inputs":[]}"#][...]
        var written: [Data] = []

        let error = await #expect(throws: SmithError.self) {
            try await session.serve(nextLine: { remaining.popFirst() }, write: { written.append($0) })
        }

        #expect(error?.payload.code == "invalid_score_request")
        #expect(written.isEmpty)
        #expect(remaining.count == 1)
    }
}

private final class StreamLoadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var events: [String] { lock.withLock { storage } }

    func record(_ event: String) {
        lock.withLock { storage.append(event) }
    }
}

/// Scores the first label at 0.9 and every other label at 0.1 for each preview.
private struct CountingTowerLoader: SigLIP2TowerLoader {
    let counter: StreamLoadCounter
    var modelRevision: String { "524a5a7d" }
    var computeUnits: MLComputeUnits { .cpuAndGPU }

    func embedLabels(_ labels: [String]) async throws -> [[Float]] {
        counter.record("embed_labels")
        return labels.map { _ in [1.0, 0.0] }
    }

    func unloadTextTower() async {
        counter.record("unload_text_tower")
    }

    func scoreImages(
        _ inputs: [PhotoPreviewScoreInput],
        labels: [String],
        labelEmbeddings: [[Float]]
    ) async throws -> [SigLIP2RawImageScore] {
        _ = labelEmbeddings
        counter.record("score:\(inputs.count)")
        return inputs.flatMap { input in
            labels.enumerated().map { index, label in
                SigLIP2RawImageScore(
                    mediaAssetId: input.mediaAssetId, label: label, score: index == 0 ? 0.9 : 0.1, degraded: false
                )
            }
        }
    }
}
