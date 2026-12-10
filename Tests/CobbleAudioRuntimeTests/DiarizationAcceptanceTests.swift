import FluidAudio
import Foundation
import SmithCore
@testable import CobbleMLRuntime
import SmithMLContract
import SmithTestSupport
import Synchronization
import Testing

@Suite("Diarization Acceptance")
struct DiarizationAcceptanceTests {
    @Test(.enabled(if: AudioRuntimeCapabilities.cachedModels().contains(Repo.nemotron3Diarization.folderName)))
    func streamedNemotronMatchesCompleteAndResetsAfterCancellation() async throws {
        let fixtures = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarization-parity")
        defer { try? FileManager.default.removeItem(at: fixtures) }
        let input = fixtures.appendingPathComponent("stream.wav")
        try AudioFixtureBuilder.writeSineWAV(to: input, durationSeconds: 34.321, sampleRate: 16_000, channels: 1)
        let samples = try AudioConverter(sampleRate: 16_000).resampleAudioFile(input)
        let diarizer = try await StreamedDiarizer.load(offline: true)
        let complete = try await AudioModelLoader.shared.load(offline: true, modelName: "Nemotron 3") {
            let models = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
            return try Nemotron3Diarizer(config: .offline, models: models).processComplete(samples)
        }
        let slices = Mutex(0)
        let cancelled = Task {
            try await diarizer.diarize(samples: samples) {
                let checks = slices.withLock { count in
                    count += 1
                    return count
                }
                if checks == 33 { withUnsafeCurrentTask { $0?.cancel() } }
                try Task.checkCancellation()
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(slices.withLock { $0 } == 33)

        let streamed = try await diarizer.diarize(samples: samples)
        #expect(streamed.frameCount == complete.frameCount)
        #expect(streamed.probabilities.count == complete.probabilities.count)
        let maxProbDiff = zip(streamed.probabilities, complete.probabilities).map { abs($0 - $1) }.max()
        #expect(maxProbDiff == 0)
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("SpeakerAligner assigns deterministic sequential SPEAKER labels across multi-speaker timelines")
    func speakerAlignerMapsMultiSpeakerTimelinesDeterministically() throws {
        // 6 seconds = 600 frames at 10 ms across 8 Nemotron speaker slots.
        // Slot 3 speaks 0.0-3.0 s; Slot 1 speaks 3.2-6.0 s (both >= 2.0 s).
        // Slot 5 has a tiny 0.3 s blip that should be dropped as noise.
        let frameCount = 600
        let numSpeakers = 8
        var probs = [Float](repeating: 0, count: frameCount * numSpeakers)
        for frame in 0..<300 {
            probs[frame * numSpeakers + 3] = 0.9
        }
        for frame in 100..<130 {
            probs[frame * numSpeakers + 5] = 0.95
        }
        for frame in 320..<600 {
            probs[frame * numSpeakers + 1] = 0.85
        }

        let words = [
            TranscriptWord(word: "Morning", start: 0.2, end: 0.6),
            TranscriptWord(word: "everyone.", start: 0.7, end: 1.2),
            TranscriptWord(word: "Ready", start: 3.4, end: 3.8),
            TranscriptWord(word: "to", start: 3.9, end: 4.1),
            TranscriptWord(word: "start?", start: 4.2, end: 4.7)
        ]

        let aligned = SpeakerAligner.align(
            words: words,
            probabilities10ms: probs,
            frameCount: frameCount,
            numSpeakers: numSpeakers,
            duration: 6.0
        )

        #expect(aligned.words.map(\.speaker) == [
            "SPEAKER_00", "SPEAKER_00", "SPEAKER_01", "SPEAKER_01", "SPEAKER_01"
        ])
        try #require(aligned.segments.count == 2)
        #expect(aligned.segments[0].speaker == "SPEAKER_00")
        #expect(aligned.segments[0].text == "Morning everyone.")
        #expect(aligned.segments[1].speaker == "SPEAKER_01")
        #expect(aligned.segments[1].text == "Ready to start?")
    }

    @Test("Diarized transcription attaches speakers without overlap fields while non-diarized stays unchanged")
    func diarizedVsNonDiarizedJSONOutput() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarize-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarize-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("meeting.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.6)

        let engine = DiarizationFixtureEngine()
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        let plainItem = try await service.transcribeFile(
            at: wavURL,
            options: TranscriptionOptions(includeWords: true, diarize: false)
        )
        let plainJSON = try encodeEnvelope(plainItem)
        let plainRaw = try #require(String(data: plainJSON, encoding: .utf8))
        #expect(!plainRaw.contains("\"speaker\""))
        #expect(engine.diarizerLoadCount == 0)

        let diarizedItem = try await service.transcribeFile(
            at: wavURL,
            options: TranscriptionOptions(includeWords: true, diarize: true, view: .full)
        )
        let diarizedJSON = try encodeEnvelope(diarizedItem)
        let diarizedRaw = try #require(String(data: diarizedJSON, encoding: .utf8))
        #expect(!diarizedRaw.contains("\"overlap\""))
        #expect(!diarizedRaw.contains("\"candidates\""))
        #expect(engine.diarizerLoadCount == 1)

        let parsed = try JSONSerialization.jsonObject(with: diarizedJSON) as? [String: Any]
        let first = try #require((parsed?["results"] as? [[String: Any]])?.first)
        let segments = try #require(first["segments"] as? [[String: Any]])
        let words = try #require(first["words"] as? [[String: Any]])
        #expect(segments.first?["speaker"] as? String == "SPEAKER_00")
        #expect(segments.last?["speaker"] as? String == "SPEAKER_01")
        #expect(words.first?["speaker"] as? String == "SPEAKER_00")
        #expect(words.last?["speaker"] as? String == "SPEAKER_01")
    }

    @Test("Offline diarization propagates both flags to the engine and fails cleanly when Nemotron 3 is uncached")
    func offlineDiarizationPropagatesAndFailsCleanly() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarize-offline")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarize-offline-stage")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)

        let engine = DiarizationFixtureEngine(failOfflineDiarizer: true)
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        do {
            _ = try await service.transcribeFile(
                at: wavURL,
                options: TranscriptionOptions(offline: true, diarize: true)
            )
            Issue.record("Expected offline diarizer failure")
        } catch let error as SmithError {
            #expect(error.code == "offline_model_unavailable")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
        #expect(engine.lastConfiguration == EngineConfiguration(offline: true, diarize: true))
    }

    @Test("cobble transcribe CLI exposes --diarize flag")
    func cliExposesDiarizeFlag() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let helpRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL, arguments: ["transcribe", "--help"]
        )
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--diarize"))
    }

    private func encodeEnvelope(_ item: TranscriptionResultItem) throws -> Data {
        try SmithRenderer.renderList(SmithPage(results: [item])).stdout
    }
}

private final class DiarizationFixtureEngine: TranscriptionEngine, @unchecked Sendable {
    private let lock = NSLock()
    private let failOfflineDiarizer: Bool
    private var diarizerLoads = 0
    private var lastConfig: EngineConfiguration?

    init(failOfflineDiarizer: Bool = false) {
        self.failOfflineDiarizer = failOfflineDiarizer
    }

    var diarizerLoadCount: Int {
        lock.withLock { diarizerLoads }
    }

    var lastConfiguration: EngineConfiguration? {
        lock.withLock { lastConfig }
    }

    private func record(_ configuration: EngineConfiguration, preparing: Bool) {
        lock.withLock {
            lastConfig = configuration
            if preparing && configuration.diarize {
                diarizerLoads += 1
            }
        }
    }

    func prepare(configuration: EngineConfiguration) async throws {
        record(configuration, preparing: true)
        if configuration.offline && configuration.diarize && failOfflineDiarizer {
            throw SmithError(
                code: "offline_model_unavailable",
                message: "Nemotron 3 diarization model is not cached and --offline disables downloads.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        _ = stagedPCMURL
        record(configuration, preparing: false)
        if configuration.diarize {
            return RawTranscriptionOutput(
                text: "Hello there. Welcome aboard.",
                duration: duration,
                words: [
                    TranscriptWord(word: "Hello", start: 0.0, end: 0.2, speaker: "SPEAKER_00"),
                    TranscriptWord(word: "there.", start: 0.2, end: 0.3, speaker: "SPEAKER_00"),
                    TranscriptWord(word: "Welcome", start: 0.35, end: 0.48, speaker: "SPEAKER_01"),
                    TranscriptWord(word: "aboard.", start: 0.48, end: 0.6, speaker: "SPEAKER_01")
                ],
                segments: [
                    TranscriptSegment(start: 0.0, end: 0.3, text: "Hello there.", speaker: "SPEAKER_00"),
                    TranscriptSegment(start: 0.35, end: 0.6, text: "Welcome aboard.", speaker: "SPEAKER_01")
                ]
            )
        }
        return RawTranscriptionOutput(
            text: "Hello there. Welcome aboard.",
            duration: duration,
            words: [
                TranscriptWord(word: "Hello", start: 0.0, end: 0.2),
                TranscriptWord(word: "there.", start: 0.2, end: 0.3),
                TranscriptWord(word: "Welcome", start: 0.35, end: 0.48),
                TranscriptWord(word: "aboard.", start: 0.48, end: 0.6)
            ],
            segments: [
                TranscriptSegment(start: 0.0, end: 0.6, text: "Hello there. Welcome aboard.")
            ]
        )
    }
}
