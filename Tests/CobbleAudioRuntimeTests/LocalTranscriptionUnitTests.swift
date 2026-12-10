import FluidAudio
import Foundation
import SmithCore
@testable import CobbleMLRuntime
@testable import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Local Transcription Unit")
struct LocalTranscriptionUnitTests {
    @Test(arguments: ["missing", "partial", "corrupt"])
    func offlineParakeetRejectsMissingAndInvalidCaches(cacheState: String) async throws {
        let root = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-parakeet-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true)
        if cacheState != "missing" {
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
            try Data("invalid vocabulary".utf8).write(to: cache.appendingPathComponent(ModelNames.ASR.vocabularyFile))
        }
        if cacheState == "corrupt" {
            // These bundle markers pass the shape check. Invalid vocabulary stops Core ML from opening the bundles.
            for name in ModelNames.ASR.requiredModelsV3() {
                let bundle = cache.appendingPathComponent(name, isDirectory: true)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
                try Data([1]).write(to: bundle.appendingPathComponent("coremldata.bin"))
                try Data("}".utf8).write(to: bundle.appendingPathComponent("model.mil"))
            }
            try #require(AsrModels.modelsExist(at: cache, version: .ultra))
        }
        let engine = FluidAudioTranscriptionEngine(parakeetCacheDirectory: cache)
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        do {
            try await engine.prepare(configuration: EngineConfiguration(offline: true))
            Issue.record("Expected an offline cache error")
        } catch let error as SmithError {
            #expect(error.code == "offline_model_unavailable")
        }
        #expect(await !engine.isLoaded)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)
    }

    @Test func invalidMediaNeverPreparesEngine() async throws {
        let directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-invalid-media")
        defer { try? FileManager.default.removeItem(at: directory) }

        let missing = directory.appendingPathComponent("missing.wav")
        let corrupt = directory.appendingPathComponent("corrupt.M4A")
        try Data("invented corrupt media".utf8).write(to: corrupt)
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: "", duration: 0))
        let service = TranscriptionService(engine: engine, temporaryRoot: directory)

        do {
            _ = try await service.transcribeFile(at: missing)
            Issue.record("Expected a missing-file error")
        } catch let error as SmithError {
            #expect(error.code == "file_not_found")
            #expect(error.exitCode == .notFound)
        }
        do {
            _ = try await service.transcribeFile(at: corrupt)
            Issue.record("Expected an unsupported-media error")
        } catch let error as SmithError {
            #expect(error.code == "unsupported_media")
            #expect(error.exitCode == .usageError)
        }
        #expect(engine.prepareCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["corrupt.M4A"])
    }

    @Test func cancellationAfterStagingRemovesPrivateDirectory() async throws {
        let directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-private-staging")
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("sample.WAV")
        try AudioFixtureBuilder.writeSineWAV(to: input)

        let task = Task {
            try await MediaAudioDecoder.withStagedPCM(from: input, temporaryRoot: directory) { staged in
                let stagedDirectory = staged.url.deletingLastPathComponent()
                let attributes = try FileManager.default.attributesOfItem(atPath: stagedDirectory.path)
                #expect(attributes[.posixPermissions] as? Int == 0o700)
                #expect(staged.url.pathExtension == "wav")
                #expect(FileManager.default.fileExists(atPath: staged.url.path))
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["sample.WAV"])
    }

    @Test func punctuationAndPausesSplitSegments() {
        let words = [
            TranscriptWord(word: "Hello", start: 0, end: 0.2),
            TranscriptWord(word: "there!", start: 0.2, end: 0.5),
            TranscriptWord(word: "Wait", start: 0.75, end: 1),
            TranscriptWord(word: "Ready?", start: 2.25, end: 2.5)
        ]
        let segments = FluidAudioTranscriptionEngine.segments(
            text: "Hello there! Wait Ready?", duration: 3, words: words
        )
        #expect(segments == [
            TranscriptSegment(start: 0, end: 0.5, text: "Hello there!"),
            TranscriptSegment(start: 0.75, end: 1, text: "Wait"),
            TranscriptSegment(start: 2.25, end: 2.5, text: "Ready?")
        ])
    }

    @Test(arguments: [(step: 0.25, firstCueCount: 25), (step: 0.5, firstCueCount: 24)])
    func segmentsRespectWordAndDurationCaps(step: Double, firstCueCount: Int) {
        let words = (0..<27).map { index in
            let start = Double(index) * step
            return TranscriptWord(word: "word", start: start, end: start + 0.25)
        }
        let segments = FluidAudioTranscriptionEngine.segments(text: "words", duration: 15, words: words)
        #expect(segments.count == 2)
        #expect(segments.first?.text.split(separator: " ").count == firstCueCount)
        #expect(segments.last?.start == Double(firstCueCount) * step)
    }

    @Test func untimedTextUsesEntireDuration() {
        let segments = FluidAudioTranscriptionEngine.segments(text: "A full transcript.", duration: 2.5, words: [])
        #expect(segments == [TranscriptSegment(start: 0, end: 2.5, text: "A full transcript.")])
        #expect(FluidAudioTranscriptionEngine.segments(text: "", duration: 2.5, words: []).isEmpty)
    }
}
