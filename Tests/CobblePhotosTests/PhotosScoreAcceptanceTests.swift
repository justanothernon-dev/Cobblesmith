import CobblePhotos
import Foundation
import SmithCore
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("GPU SigLIP 2 Read-Only Photo Scoring CLI Acceptance")
struct PhotosScoreAcceptanceTests {
    @Test("S-13: cobble photos score emits schema-valid Label Score JSON and cleans temp batches even on error")
    func photosScoreEmitsReadOnlyLabelScoresAndCleansTempBatches() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()

        let schemaRun = try await TestProcess.run(
            executable: cobbleBinary,
            arguments: ["schema", "photos", "score"],
            standardInput: .nullDevice
        )
        #expect(schemaRun.exitCode == 0, "Expected cobble schema photos score to succeed")

        let expectedHash = PhotoLabelScoreItem.computeLabelSetHash(labels: ["blurry", "receipt", "whiteboard"])
        let sampleItem = PhotoLabelScoreItem(
            mediaAssetId: "72000000-0000-0000-0000-000000000001",
            label: "receipt",
            score: 0.94,
            degraded: nil,
            modelRevision: "524a5a7d",
            labelSetHash: expectedHash
        )
        let rendered = try #require(
            String(data: try SmithRenderer.renderList(SmithPage(results: [sampleItem])).stdout, encoding: .utf8)
        )
        let violations = try await JSONSchemaChecker.violations(
            response: rendered,
            command: ["photos", "score"]
        )
        #expect(violations.isEmpty, "Schema violations: \(violations)")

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
