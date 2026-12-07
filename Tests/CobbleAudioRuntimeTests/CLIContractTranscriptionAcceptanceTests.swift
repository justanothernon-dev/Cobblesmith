import CobbleAudioRuntime
import CobbleVoiceMemos
import SmithMLContract
import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CLI Output Contract Memos, Transcribe & Legacy Removal Acceptance (S-05, S-07, S-13, S-14)")
struct CLIContractTranscriptionAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("S-05 & S-13: Memos list defaults to limit 25, preserves local/hasEmbeddedTranscript false, and honors view")
    func memosDefaultLimitFalsePreservationAndView() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-contract")
        defer { try? FileManager.default.removeItem(at: dir) }
        let localURL = dir.appendingPathComponent("memo.m4a")
        try Data("audio".utf8).write(to: localURL)

        let service = Self.makeMemosService(localURL: localURL)

        let summaryItems = try await service.list(filter: VoiceMemoListFilter(view: .summary))
        #expect(summaryItems.count == 25)
        let summaryRendered = try SmithRenderer.renderList(SmithPage(results: summaryItems))
        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
        )
        let summaryRows = try #require(summaryRoot["results"] as? [[String: Any]])
        let cloudMemo = try #require(summaryRows.first { $0["id"] as? String == "30" })
        #expect(cloudMemo["local"] as? Bool == false)
        #expect(cloudMemo["hasEmbeddedTranscript"] as? Bool == false)
        #expect(cloudMemo["uniqueId"] == nil)
        let summaryString = String(bytes: summaryRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: summaryString, command: ["memos", "list"], view: .summary
        ).isEmpty)

        let fullItems = try await service.list(filter: VoiceMemoListFilter(limit: 2, view: .full))
        let fullRendered = try SmithRenderer.renderList(SmithPage(results: fullItems))
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any])
        let fullFirst = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect(fullFirst["uniqueId"] as? String == "UUID-MEMO-30")
        let fullString = String(bytes: fullRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: fullString, command: ["memos", "list"], view: .full
        ).isEmpty)

        try await Self.assertSilentTranscriptViews(service: service)
    }

    private static func assertSilentTranscriptViews(service: VoiceMemosService) async throws {
        let silentSummary = try await service.transcript(for: "29", view: .summary)
        let silentRendered = try SmithRenderer.renderList(SmithPage(results: [silentSummary]))
        let silentRoot = try #require(try JSONSerialization.jsonObject(with: silentRendered.stdout) as? [String: Any])
        let silentItem = try #require((silentRoot["results"] as? [[String: Any]])?.first)
        #expect(silentItem["text"] as? String == "")
        #expect(silentItem["segments"] == nil)

        let silentFull = try await service.transcript(for: "29", view: .full)
        let silentFullRendered = try SmithRenderer.renderList(SmithPage(results: [silentFull]))
        let silentFullRoot = try #require(
            try JSONSerialization.jsonObject(with: silentFullRendered.stdout) as? [String: Any]
        )
        let silentFullItem = try #require((silentFullRoot["results"] as? [[String: Any]])?.first)
        #expect((silentFullItem["segments"] as? [[String: Any]])?.count == 1)
    }

    @Test("S-05, S-07 & S-14: Transcribe batch partial failure exits 5, honors view, and removes legacy bridge")
    func transcribeBatchExitFiveViewAndLegacyBridgeRemoved() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-tx-contract")
        let stagingDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-tx-stage")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingDir)
        }
        let wavURL = fixturesDir.appendingPathComponent("ok.wav")
        let badURL = fixturesDir.appendingPathComponent("bad.mkv")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)
        try Data("bad".utf8).write(to: badURL)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "Spoken line.",
                duration: 0.5,
                segments: [TranscriptSegment(start: 0.0, end: 0.5, text: "Spoken line.")]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingDir)

        let summaryBatch = try await service.transcribeBatch(
            urls: [wavURL, badURL], options: TranscriptionOptions(view: .summary)
        )
        let summaryPage = SmithPage(results: summaryBatch.items, hasBatchPartialFailure: summaryBatch.partialFailure)
        let summaryRendered = try SmithRenderer.renderList(summaryPage)
        #expect(summaryRendered.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let summaryRoot = try #require(
            try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
        )
        let summaryItems = try #require(summaryRoot["results"] as? [[String: Any]])
        #expect(summaryItems[0]["segments"] == nil)
        #expect((summaryItems[1]["error"] as? [String: Any])?["version"] == nil)
        let summaryString = String(bytes: summaryRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: summaryString, command: ["transcribe"], view: .summary
        ).isEmpty)

        let fullBatch = try await service.transcribeBatch(
            urls: [wavURL], options: TranscriptionOptions(view: .full)
        )
        let fullRendered = try SmithRenderer.renderList(SmithPage(results: fullBatch.items))
        let fullRoot = try #require(try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any])
        let fullFirst = try #require((fullRoot["results"] as? [[String: Any]])?.first)
        #expect((fullFirst["segments"] as? [[String: Any]])?.count == 1)
        let fullString = String(bytes: fullRendered.stdout, encoding: .utf8) ?? ""
        #expect(try await JSONSchemaChecker.violations(
            response: fullString, command: ["transcribe"], view: .full
        ).isEmpty)

        try Self.assertLegacyEnvelopeTypesRemoved(repoRoot: repoRoot)
    }

    private static func makeMemosService(localURL: URL) -> VoiceMemosService {
        var records: [VoiceMemoRecord] = []
        for idx in stride(from: 30, through: 1, by: -1) {
            let isCloudOnly = idx == 30
            let timestamp = 1_785_000_000.0 + Double(idx * 60)
            records.append(VoiceMemoRecord(
                id: "\(idx)",
                uniqueId: "UUID-MEMO-\(idx)",
                title: "Memo \(idx)",
                date: Date(timeIntervalSince1970: timestamp),
                duration: 12.0,
                localAudioURL: isCloudOnly ? nil : localURL,
                localAudioSize: isCloudOnly ? 0 : 5,
                hasEmbeddedTranscript: !isCloudOnly
            ))
        }
        let store = FixtureVoiceMemosStore(
            records: records,
            transcripts: [
                "29": VoiceMemoTranscriptResult(
                    id: "29", title: "Memo 29", source: "apple_tsrp", locale: "en_US", text: "",
                    segments: [TranscriptSegment(start: 0.0, end: 1.0, text: "")]
                )
            ]
        )
        return VoiceMemosService(store: store)
    }

    private static func assertLegacyEnvelopeTypesRemoved(repoRoot: URL) throws {
        let banned = ["Smith" + "Meta", "Smith" + "Envelope", "SmithResponse" + "Envelope"]
        for folder in ["Sources", "Tests"] {
            let rootURL = repoRoot.appendingPathComponent(folder, isDirectory: true)
            let enumerator = FileManager.default.enumerator(at: rootURL, includingPropertiesForKeys: nil)
            while let fileURL = enumerator?.nextObject() as? URL {
                guard fileURL.pathExtension == "swift",
                      fileURL.lastPathComponent != "CLIContractTranscriptionAcceptanceTests.swift",
                      let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
                for token in banned {
                    #expect(!content.contains(token), "Legacy \(token) survived in \(fileURL.lastPathComponent)")
                }
            }
        }
    }
}
