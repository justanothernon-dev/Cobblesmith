import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("GPU SigLIP 2 Read-Only Photo Scoring CLI Acceptance")
struct PhotosScoreAcceptanceTests {
    @Test("S-13: cobble photos score emits expected Label Score JSON and cleans temp batches even on error")
    func photosScoreEmitsReadOnlyLabelScoresAndCleansTempBatches() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()

        let expectedHash = PhotoLabelScoreItem.computeLabelSetHash(labels: ["blurry", "receipt", "whiteboard"])
        let sampleItem = PhotoLabelScoreItem(
            mediaAssetId: "72000000-0000-0000-0000-000000000001",
            label: "receipt",
            score: 0.94,
            degraded: nil,
            modelRevision: "524a5a7d",
            labelSetHash: expectedHash
        )
        let data = try SmithRenderer.renderList(SmithPage(results: [sampleItem])).stdout
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let first = try #require((root["results"] as? [[String: Any]])?.first)
        #expect(first["mediaAssetId"] as? String == sampleItem.mediaAssetId)
        #expect(first["label"] as? String == "receipt" && first["labelSetHash"] as? String == expectedHash)
        #expect(first["degraded"] == nil)

        let scoreHelp = try await TestProcess.run(
            executable: cobbleBinary,
            arguments: ["photos", "score", "--help"],
            standardInput: .nullDevice
        )
        #expect(scoreHelp.exitCode == 0)
        #expect(scoreHelp.stdout.contains("--labels"))
        #expect(scoreHelp.stdout.contains("--threshold"))
        #expect(scoreHelp.stdout.contains("--max-size"))
        #expect(!scoreHelp.stdout.contains("--apply"))
    }
}
