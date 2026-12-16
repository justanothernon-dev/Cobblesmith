import Foundation
import SmithCore
import CobbleMLRuntime
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Batch, Auto-Spill, and Export Acceptance")
struct BatchAndExportAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Multi-file batch loads engine once, preserves order on partial failure, and records inline error")
    func batchLoadsOnceAndPreservesOrderOnPartialFailure() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-batch-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-batch-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let good1 = fixturesDir.appendingPathComponent("first.wav")
        let bad = fixturesDir.appendingPathComponent("broken.mkv")
        let good2 = fixturesDir.appendingPathComponent("second.wav")
        try AudioFixtureBuilder.writeSineWAV(to: good1, durationSeconds: 0.5)
        try Data("unsupported-mkv".utf8).write(to: bad)
        try AudioFixtureBuilder.writeSineWAV(to: good2, durationSeconds: 0.5)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "Batch transcript line.",
                duration: 0.5,
                segments: [TranscriptSegment(start: 0, end: 0.5, text: "Batch transcript line.")]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)
        let batch = try await service.transcribeBatch(urls: [good1, bad, good2])

        #expect(engine.prepareCount == 1)
        #expect(batch.partialFailure == true)
        #expect(batch.items.count == 3)
        #expect(batch.items[0].file == good1.path)
        #expect(batch.items[0].text == "Batch transcript line.")
        #expect(batch.items[1].file == bad.path)
        #expect(batch.items[1].error?.code == "unsupported_media")
        #expect(batch.items[2].file == good2.path)
        #expect(batch.items[2].text == "Batch transcript line.")
    }

    @Test("Transcripts over 8,000 characters spill to cache JSON unless --inline is passed")
    func longTranscriptAutoSpillsToCacheUnlessInline() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-spill-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-spill-staging")
        let cacheDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-spill-cache")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
            try? FileManager.default.removeItem(at: cacheDir)
        }

        let wavURL = fixturesDir.appendingPathComponent("long-recording.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)

        let longText = String(repeating: "a", count: 8_001)
        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: longText,
                duration: 0.5,
                segments: [TranscriptSegment(start: 0, end: 0.5, text: longText)]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        let spilledBatch = try await service.transcribeBatch(
            urls: [wavURL],
            options: TranscriptionOptions(inline: false, cacheDirectoryURL: cacheDir)
        )
        let spilled = try #require(spilledBatch.items.first)
        #expect(spilled.text == nil)
        #expect(spilled.segments == nil)
        #expect(spilled.durationSeconds == 0.5)
        let savedPath = try #require(spilled.saved?.first)
        #expect(savedPath.hasPrefix(cacheDir.path))
        #expect(savedPath.hasSuffix(".json"))
        let spilledData = try Data(contentsOf: URL(fileURLWithPath: savedPath))
        let spilledJSON = try JSONSerialization.jsonObject(with: spilledData) as? [String: Any]
        #expect(spilledJSON?["text"] as? String == longText)
        let sourceNeighbors = try FileManager.default.contentsOfDirectory(atPath: fixturesDir.path)
        #expect(sourceNeighbors == ["long-recording.wav"])

        let inlineBatch = try await service.transcribeBatch(
            urls: [wavURL],
            options: TranscriptionOptions(inline: true, cacheDirectoryURL: cacheDir)
        )
        let inlineItem = try #require(inlineBatch.items.first)
        #expect(inlineItem.text == longText)
        #expect(inlineItem.saved == nil)
    }

    @Test("Exports write well-formed JSON, TXT, SRT, and VTT files and return compact saved receipts")
    func exportsWriteAllFormatsWithCompactReceipts() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-export-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-export-staging")
        let outDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-export-out")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
            try? FileManager.default.removeItem(at: outDir)
        }

        let wavURL = fixturesDir.appendingPathComponent("demo.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "First cue. Second cue.",
                duration: 2.5,
                segments: [
                    TranscriptSegment(start: 0.0, end: 1.25, text: "First cue.", speaker: "SPEAKER_00"),
                    TranscriptSegment(start: 1.25, end: 2.5, text: "Second cue.", speaker: "SPEAKER_01")
                ]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)
        let stem = outDir.appendingPathComponent("delivered").path
        let batch = try await service.transcribeBatch(
            urls: [wavURL],
            options: TranscriptionOptions(format: .all, outPath: stem)
        )
        let receipt = try #require(batch.items.first)
        #expect(receipt.text == nil)
        #expect(receipt.saved?.count == 4)

        let srt = try String(contentsOfFile: "\(stem).srt", encoding: .utf8)
        let vtt = try String(contentsOfFile: "\(stem).vtt", encoding: .utf8)
        let txt = try String(contentsOfFile: "\(stem).txt", encoding: .utf8)
        let jsonData = try Data(contentsOf: URL(fileURLWithPath: "\(stem).json"))
        let jsonObj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]

        #expect(srt.contains("00:00:00,000 --> 00:00:01,250"))
        #expect(srt.contains("First cue."))
        #expect(vtt.hasPrefix("WEBVTT"))
        #expect(vtt.contains("00:00:01.250 --> 00:00:02.500"))
        #expect(txt.contains("First cue."))
        #expect(jsonObj?["text"] as? String == "First cue. Second cue.")
    }

    @Test("Export refuses to overwrite any input audio file before modifying source bytes")
    func exportRefusesToOverwriteInputFile() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-overwrite-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-overwrite-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("original.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)
        let originalBytes = try Data(contentsOf: wavURL)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(text: "Do not overwrite.", duration: 0.5)
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        do {
            _ = try await service.transcribeBatch(
                urls: [wavURL],
                options: TranscriptionOptions(format: .txt, outPath: wavURL.path)
            )
            Issue.record("Expected overwrite_refused error when --out targets an input audio file")
        } catch let error as SmithError {
            #expect(error.code == "overwrite_refused")
        }

        #expect(try Data(contentsOf: wavURL) == originalBytes)
    }

    @Test("cobble transcribe exits 5 with per-file errors when a batch fails")
    func cliExposesBatchFlagsAndExitFiveResults() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let helpRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL, arguments: ["transcribe", "--help"]
        )
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--inline"))
        #expect(helpRun.stdout.contains("--timestamps"))
        #expect(!helpRun.stdout.contains("--view"))
        #expect(helpRun.stdout.contains("--format"))
        #expect(helpRun.stdout.contains("--out"))
        #expect(helpRun.stdout.contains("--out-dir"))

        let tempDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-cli-batch")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bad1 = tempDir.appendingPathComponent("one.mkv")
        let bad2 = tempDir.appendingPathComponent("two.webm")
        try Data("a".utf8).write(to: bad1)
        try Data("b".utf8).write(to: bad2)

        var env = ProcessInfo.processInfo.environment
        env["COBBLE_APP_BUNDLE"] = tempDir.appendingPathComponent("MissingCobblesmith.app").path

        let batchRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", "--timestamps", bad1.path, bad2.path],
            environment: env
        )
        #expect(batchRun.exitCode == SmithExitCode.runtimeOrUncertainFailure.rawValue)
        #expect(batchRun.stderr.isEmpty)
        let payload = try JSONSerialization.jsonObject(with: Data(batchRun.stdout.utf8)) as? [String: Any]
        let results = payload?["results"] as? [[String: Any]]
        #expect(payload?.keys.sorted() == ["results"])
        #expect((results?.first?["error"] as? [String: Any])?["version"] == nil)
        #expect((results?.first?["error"] as? [String: Any])?["commit"] == nil)
        #expect(results?.count == 2)
        #expect((results?[0]["error"] as? [String: Any])?["code"] as? String == "unsupported_media")
        #expect((results?[1]["error"] as? [String: Any])?["code"] as? String == "unsupported_media")
    }
}
