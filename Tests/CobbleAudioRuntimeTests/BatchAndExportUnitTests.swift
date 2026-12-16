import Foundation
import SmithCore
import CobbleMLRuntime
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Batch and Export Units")
struct BatchAndExportUnitTests {
    private struct Harness {
        let service: TranscriptionService
        let engine: RecordingFixtureEngine
        let root: URL
    }

    private func makeHarness(text: String) throws -> Harness {
        let root = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-batch-unit")
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: text, duration: 0.5))
        return Harness(service: TranscriptionService(engine: engine, temporaryRoot: root), engine: engine, root: root)
    }

    @Test func spillsOnlyAboveEightThousandCharacters() async throws {
        for (count, spills) in [(8_000, false), (8_001, true)] {
            let harness = try makeHarness(text: String(repeating: "b", count: count))
            let (service, root) = (harness.service, harness.root)
            defer { try? FileManager.default.removeItem(at: root) }
            let input = root.appendingPathComponent("boundary.wav")
            try AudioFixtureBuilder.writeSineWAV(to: input, durationSeconds: 0.5)
            let cache = root.appendingPathComponent("cache", isDirectory: true)

            let batch = try await service.transcribeBatch(
                urls: [input], options: TranscriptionOptions(cacheDirectoryURL: cache)
            )
            let item = try #require(batch.items.first)
            if !spills { #expect(item.text?.count == count) }
            #expect((item.text == nil) == spills)
            #expect((item.saved?.count == 1) == spills)
            #expect(FileManager.default.fileExists(atPath: cache.path) == spills)
        }
    }

    @Test func subtitleTimestampsFormatHoursAndMilliseconds() {
        let segments = [
            TranscriptSegment(start: 3_725.004, end: 3_726.5, text: "Late cue.", speaker: "SPEAKER_01"),
            TranscriptSegment(start: 36_000, end: 36_001.999, text: "Ten hours.")
        ]
        let srt = TranscriptExporter.renderSRT(segments: segments)
        let vtt = TranscriptExporter.renderVTT(segments: segments)

        #expect(srt == "1\n01:02:05,004 --> 01:02:06,500\n[SPEAKER_01] Late cue.\n\n"
            + "2\n10:00:00,000 --> 10:00:01,999\nTen hours.\n")
        #expect(vtt == "WEBVTT\n\n01:02:05.004 --> 01:02:06.500\n[SPEAKER_01] Late cue.\n\n"
            + "10:00:00.000 --> 10:00:01.999\nTen hours.\n")
        #expect(TranscriptExporter.renderTXT(text: "Late cue. Ten hours.", segments: segments)
            == "[SPEAKER_01] Late cue.\nTen hours.\n")
    }

    @Test func outDirDisambiguatesDuplicateStems() async throws {
        let harness = try makeHarness(text: "Same name.")
        let (service, engine, root) = (harness.service, harness.engine, harness.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("a/meeting.wav")
        let secondWAV = root.appendingPathComponent("b/meeting.wav")
        for url in [first, secondWAV] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try AudioFixtureBuilder.writeSineWAV(to: url, durationSeconds: 0.5)
        }
        let outDir = root.appendingPathComponent("exports", isDirectory: true)

        let batch = try await service.transcribeBatch(
            urls: [first, secondWAV], options: TranscriptionOptions(format: .txt, outDir: outDir.path)
        )

        #expect(engine.prepareCount == 1)
        #expect(batch.items.map { $0.saved ?? [] } == [
            [outDir.appendingPathComponent("meeting.txt").path],
            [outDir.appendingPathComponent("meeting-2.txt").path]
        ])
        #expect(batch.items.allSatisfy { $0.text == nil && $0.segments == nil })
    }

    @Test func refusesOutPathThatSymlinksToAnInput() async throws {
        let harness = try makeHarness(text: "Keep source.")
        let (service, engine, root) = (harness.service, harness.engine, harness.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("source.wav")
        try AudioFixtureBuilder.writeSineWAV(to: input, durationSeconds: 0.5)
        let original = try Data(contentsOf: input)
        let link = root.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: input)

        await #expect {
            _ = try await service.transcribeBatch(
                urls: [input], options: TranscriptionOptions(format: .txt, outPath: link.path)
            )
        } throws: { ($0 as? SmithError)?.code == "overwrite_refused" }

        #expect(engine.prepareCount == 0)
        #expect(try Data(contentsOf: input) == original)
    }

    @Test func formatWithoutDestinationIsUsageError() async throws {
        let harness = try makeHarness(text: "Unused.")
        let (service, engine, root) = (harness.service, harness.engine, harness.root)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: input, durationSeconds: 0.5)

        await #expect {
            _ = try await service.transcribeBatch(urls: [input], options: TranscriptionOptions(format: .srt))
        } throws: { error in
            let error = error as? SmithError
            return error?.code == "usage_error" && error?.exitCode == .usageError
        }
        #expect(engine.prepareCount == 0)
    }
}
