import CobbleMLRuntime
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

    @Test("S-05 & S-13: Memos list defaults to 25, rounds durationSeconds, and keeps false flags")
    func memosDefaultLimitFalsePreservationAndGet() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-contract")
        defer { try? FileManager.default.removeItem(at: dir) }
        let localURL = dir.appendingPathComponent("memo.m4a")
        try Data("audio".utf8).write(to: localURL)

        let service = Self.makeMemosService(localURL: localURL)

        let items = try await service.list(filter: VoiceMemoListFilter())
        #expect(items.count == 25)
        let rendered = try SmithRenderer.renderList(SmithPage(results: items))
        let root = try #require(
            try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any]
        )
        let rows = try #require(root["results"] as? [[String: Any]])
        let cloudMemo = try #require(rows.first { $0["id"] as? String == "30" })
        #expect(cloudMemo["local"] as? Bool == false)
        #expect(cloudMemo["hasTranscript"] as? Bool == false)
        #expect(cloudMemo["hasEmbeddedTranscript"] == nil)
        #expect(cloudMemo["durationSeconds"] as? Double == 12.0)
        #expect(cloudMemo["duration"] == nil)
        #expect(cloudMemo["uniqueId"] == nil)

        try await Self.assertEmptyTranscriptOmitted(service: service)
    }

    private static func assertEmptyTranscriptOmitted(service: VoiceMemosService) async throws {
        let silent = try await service.get(id: "29")
        let silentRendered = try SmithRenderer.renderList(SmithPage(results: [silent]))
        let silentRoot = try #require(try JSONSerialization.jsonObject(with: silentRendered.stdout) as? [String: Any])
        let silentItem = try #require((silentRoot["results"] as? [[String: Any]])?.first)
        #expect(silentItem["transcript"] == nil)
        #expect(silentItem["hasTranscript"] as? Bool == false)
        #expect(silentItem["segments"] == nil)
        #expect(silentItem["characters"] == nil)
        #expect(silentItem["source"] == nil)
        #expect(silentItem["locale"] == nil)
    }

    @Test("S-05, S-07 & S-14: Transcribe batch partial failure exits 5, honors --timestamps, and removes legacy bridge")
    func transcribeBatchExitFiveTimestampsAndLegacyBridgeRemoved() async throws {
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
                duration: 0.54,
                segments: [TranscriptSegment(start: 0.0, end: 0.5, text: "Spoken line.")]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingDir)

        let plainBatch = try await service.transcribeBatch(
            urls: [wavURL, badURL], options: TranscriptionOptions()
        )
        let plainPage = SmithPage(results: plainBatch.items, hasBatchPartialFailure: plainBatch.partialFailure)
        let plainRendered = try SmithRenderer.renderList(plainPage)
        #expect(plainRendered.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        let plainRoot = try #require(
            try JSONSerialization.jsonObject(with: plainRendered.stdout) as? [String: Any]
        )
        let plainItems = try #require(plainRoot["results"] as? [[String: Any]])
        #expect(plainItems[0]["durationSeconds"] as? Double == 0.5)
        #expect(plainItems[0]["duration"] == nil)
        #expect(plainItems[0]["characters"] == nil)
        #expect(plainItems[0]["segments"] == nil)
        #expect((plainItems[1]["error"] as? [String: Any])?["version"] == nil)

        let timedBatch = try await service.transcribeBatch(
            urls: [wavURL], options: TranscriptionOptions(includeTimestamps: true)
        )
        let timedRendered = try SmithRenderer.renderList(SmithPage(results: timedBatch.items))
        let timedRoot = try #require(try JSONSerialization.jsonObject(with: timedRendered.stdout) as? [String: Any])
        let timedFirst = try #require((timedRoot["results"] as? [[String: Any]])?.first)
        #expect((timedFirst["segments"] as? [[String: Any]])?.count == 1)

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
                duration: 12.04,
                localAudioURL: isCloudOnly ? nil : localURL,
                localAudioSize: isCloudOnly ? 0 : 5,
                hasEmbeddedTranscript: !isCloudOnly
            ))
        }
        let store = FixtureVoiceMemosStore(
            records: records,
            transcripts: [
                "29": ""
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
