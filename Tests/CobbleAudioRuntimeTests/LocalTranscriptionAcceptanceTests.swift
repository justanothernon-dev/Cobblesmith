import AVFoundation
import FluidAudio
import Foundation
import SmithCore
import CobbleMLRuntime
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Local Transcription Acceptance")
struct LocalTranscriptionAcceptanceTests {
    private struct DecodedProbe: Sendable {
        let sampleRate: Int
        let channels: Int
        let duration: Double
        let fileExisted: Bool
    }

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Package.swift links FluidAudio only into CobbleMLRuntime and TSRP only into CobbleVoiceMemos")
    func packageManifestLinksFluidAudioDiarizerAndTSRP() throws {
        let manifestURL = repoRoot.appendingPathComponent("Package.swift")
        let manifest = try String(contentsOf: manifestURL, encoding: .utf8)

        #expect(manifest.contains("https://github.com/FluidInference/FluidAudio"))
        let fluidTraits = #""Diarizer", .trait(name: "TTS", condition: .when(traits: ["MLAudioTTS"]))"#
        #expect(manifest.contains(fluidTraits))
        #expect(!manifest.contains("branch:"))
        #expect(manifest.contains("https://github.com/mattt/TSRP"))

        let audioRuntimeSection = try targetSection(named: "CobbleMLRuntime", in: manifest)
        #expect(audioRuntimeSection.contains("FluidAudio"))
        #expect(!audioRuntimeSection.contains("TSRP"))

        let voiceMemosSection = try targetSection(named: "CobbleVoiceMemos", in: manifest)
        #expect(voiceMemosSection.contains("TSRP"))
        #expect(!voiceMemosSection.contains("FluidAudio"))

        for zeroML in ["SmithMLContract", "cobble"] {
            let section = try targetSection(named: zeroML, in: manifest)
            #expect(!section.contains("FluidAudio"), "Unexpected FluidAudio in \(zeroML)")
            #expect(!section.contains("CobbleMLRuntime"), "Unexpected CobbleMLRuntime in \(zeroML)")
        }

        let coreSection = try targetSection(named: "SmithCore", in: manifest)
        #expect(!coreSection.contains("FluidAudio"))
        #expect(!coreSection.contains("TSRP"))
    }

    @Test("AVAssetReader decodes wav and m4a to 16 kHz mono PCM and removes temp staging after completion")
    func avAssetReaderDecodesAppleContainersTo16kHzMono() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-decode-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-decode-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("sample.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.6)

        let m4aURL = fixturesDir.appendingPathComponent("sample.m4a")
        try await AudioFixtureBuilder.writeSyntheticM4A(to: m4aURL, durationSeconds: 0.6)

        for inputURL in [wavURL, m4aURL] {
            let probe = try await MediaAudioDecoder.withStagedPCM(
                from: inputURL,
                temporaryRoot: stagingRoot
            ) { staged -> DecodedProbe in
                let audioFile = try AVAudioFile(forReading: staged.url)
                return DecodedProbe(
                    sampleRate: Int(audioFile.processingFormat.sampleRate.rounded()),
                    channels: Int(audioFile.processingFormat.channelCount),
                    duration: staged.duration,
                    fileExisted: FileManager.default.fileExists(atPath: staged.url.path)
                )
            }

            #expect(probe.sampleRate == 16_000)
            #expect(probe.channels == 1)
            #expect(probe.duration > 0.3)
            #expect(probe.fileExisted)
            #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)
        }
    }

    @Test("AVAssetReader removes temporary staging on thrown error and task cancellation")
    func avAssetReaderCleansStagingOnErrorAndCancellation() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-cleanup-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-cleanup-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("sample.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.6)

        struct ExpectedBoom: Error {}
        await #expect(throws: ExpectedBoom.self) {
            _ = try await MediaAudioDecoder.withStagedPCM(from: wavURL, temporaryRoot: stagingRoot) { _ -> Int in
                throw ExpectedBoom()
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)

        let cancelledTask = Task {
            try await MediaAudioDecoder.withStagedPCM(from: wavURL, temporaryRoot: stagingRoot) { _ in
                try Task.checkCancellation()
                return true
            }
        }
        cancelledTask.cancel()
        _ = await cancelledTask.result
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)
    }

    @Test("Unsupported non-Apple containers fail cleanly with unsupported_media and leave no temp files")
    func unsupportedContainersFailWithUnsupportedMedia() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-bad-media")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-bad-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        for ext in ["mkv", "webm"] {
            let badURL = fixturesDir.appendingPathComponent("clip.\(ext)")
            try Data("synthetic-non-apple-container".utf8).write(to: badURL)

            do {
                _ = try await MediaAudioDecoder.withStagedPCM(from: badURL, temporaryRoot: stagingRoot) { _ in
                    true
                }
                Issue.record("Expected unsupported_media error for .\(ext)")
            } catch let error as SmithError {
                #expect(error.code == "unsupported_media")
            }

            #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)
        }
    }

    @Test("Transcription omits segments by default and emits them with --timestamps")
    func serviceShapesInlineTranscriptWithOptionalWordsAndTimestamps() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-svc-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-svc-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("note.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.6)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "Hello from Cobblesmith.",
                duration: 0.6,
                words: [
                    TranscriptWord(word: "Hello", start: 0.0, end: 0.2),
                    TranscriptWord(word: "from", start: 0.2, end: 0.35),
                    TranscriptWord(word: "Cobblesmith.", start: 0.35, end: 0.6)
                ],
                segments: [TranscriptSegment(start: 0.0, end: 0.6, text: "Hello from Cobblesmith.")]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        let compact = try await encodeFirstResult(
            service.transcribeFile(at: wavURL, options: TranscriptionOptions(includeWords: false))
        )
        #expect(compact["file"] as? String == wavURL.path)
        #expect(compact["text"] as? String == "Hello from Cobblesmith.")
        #expect(compact["characters"] == nil)
        #expect((compact["durationSeconds"] as? Double ?? 0) > 0.3)
        #expect(compact["duration"] == nil)
        #expect(compact["segments"] == nil)
        #expect(compact["words"] == nil)

        let withWords = try await encodeFirstResult(
            service.transcribeFile(at: wavURL, options: TranscriptionOptions(includeWords: true))
        )
        let wordEntries = withWords["words"] as? [[String: Any]]
        #expect(wordEntries?.count == 3)
        #expect(wordEntries?.first?["word"] as? String == "Hello")
        #expect(withWords["segments"] == nil)

        let timedOpts = TranscriptionOptions(includeTimestamps: true)
        let timed = try await encodeFirstResult(service.transcribeFile(at: wavURL, options: timedOpts))
        #expect((timed["segments"] as? [[String: Any]])?.count == 1)
        #expect(timed["words"] == nil)
    }

    @Test("Offline flag propagates to TranscriptionEngine and surfaces uncached offline errors cleanly")
    func offlineFlagPropagatesAndSurfacesFailure() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-offline-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-offline-staging")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let wavURL = fixturesDir.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wavURL, durationSeconds: 0.5)

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(text: "unused", duration: 0.5),
            offlineError: SmithError(
                code: "offline_model_unavailable",
                message: "Parakeet Ultra is not cached locally and --offline disables network downloads.",
                exitCode: .runtimeOrUncertainFailure
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        do {
            _ = try await service.transcribeFile(at: wavURL, options: TranscriptionOptions(offline: true))
            Issue.record("Expected offline failure when model is uncached")
        } catch let error as SmithError {
            #expect(error.code == "offline_model_unavailable")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }

        #expect(engine.recordedConfigurations.contains(where: { $0.offline == true }))
    }

    @Test("cobble transcribe runs local files in-process with zero permissions and emits structured CLI errors")
    func cliLocalTranscribeIsZeroPermissionAndStructured() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let helpRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL, arguments: ["transcribe", "--help"]
        )
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--words"))
        #expect(helpRun.stdout.contains("--offline"))
        #expect(!helpRun.stdout.contains("--json"))
        #expect(!helpRun.stdout.contains("--human"))

        let tempDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-cli-local")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let badMediaURL = tempDir.appendingPathComponent("recording.mkv")
        try Data("not-an-apple-media-file".utf8).write(to: badMediaURL)

        var env = ProcessInfo.processInfo.environment
        env["COBBLE_APP_BUNDLE"] = tempDir.appendingPathComponent("NonexistentCobblesmith.app").path

        let mkvRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", badMediaURL.path],
            environment: env
        )
        #expect(mkvRun.exitCode != 0)
        #expect(mkvRun.exitCode != SmithExitCode.permissionOrGuardBlocked.rawValue)
        let mkvJSON = try JSONSerialization.jsonObject(with: Data(mkvRun.stdout.utf8)) as? [String: Any]
        #expect((mkvJSON?["error"] as? [String: Any])?["code"] as? String == "unsupported_media")

        let missingURL = tempDir.appendingPathComponent("missing.wav")
        let missingRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", missingURL.path],
            environment: env
        )
        #expect(missingRun.exitCode == SmithExitCode.notFound.rawValue)
        let missingJSON = try JSONSerialization.jsonObject(with: Data(missingRun.stdout.utf8)) as? [String: Any]
        #expect(((missingJSON?["error"] as? [String: Any])?["code"] as? String)?.isEmpty == false)
    }

    private func targetSection(named targetName: String, in manifest: String) throws -> String {
        let start = try #require(manifest.range(of: "name: \"\(targetName)\""))
        let openIndex = try #require(manifest[..<start.lowerBound].lastIndex(of: "("))
        var depth = 0
        var cursor = openIndex
        while cursor < manifest.endIndex {
            let char = manifest[cursor]
            if char == "(" {
                depth += 1
            } else if char == ")" {
                depth -= 1
                if depth == 0 {
                    return String(manifest[openIndex...cursor])
                }
            }
            cursor = manifest.index(after: cursor)
        }
        return String(manifest[openIndex...])
    }

    private func encodeFirstResult(_ item: TranscriptionResultItem) throws -> [String: Any] {
        let data = try SmithRenderer.renderList(SmithPage(results: [item])).stdout
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return try #require((json?["results"] as? [[String: Any]])?.first)
    }
}

extension LocalTranscriptionAcceptanceTests {
    @Test func passiveAudioCacheStatusRequiresModelFilesAndDoesNotCreateRoots() throws {
        let root = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-passive-audio-cache")
        defer { try? FileManager.default.removeItem(at: root) }
        let modelCache = root.appendingPathComponent("asr", isDirectory: true)
        let speechCache = root.appendingPathComponent("tts", isDirectory: true)
        #expect(AudioRuntimeCapabilities.cachedModels(in: modelCache, speechModelsIn: speechCache).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        let paths = [
            "asr/parakeet-ultra/Encoder.mlmodelc/coremldata.bin",
            "asr/nemotron-3-diarization/monolithic/v2/Nemotron3Diarizer_offline.mlmodelc/coremldata.bin",
            "tts/pocket-tts/phonon/phonon-31m-en/arch.json"
        ]
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try Data([1]).write(to: url)
        }
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        #expect(AudioRuntimeCapabilities.cachedModels(in: modelCache, speechModelsIn: speechCache).isEmpty)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() == before)

        let diarizer = modelCache.appendingPathComponent(Repo.nemotron3Diarization.folderName)
        let config = Nemotron3Config.offline
        let bundle = diarizer.appendingPathComponent("\(config.hubSubdirectory)/\(config.modelFileName)")
        let weights = bundle.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: false)
        try Data([1]).write(to: weights.appendingPathComponent("weight.bin"))
        try Data([1]).write(to: bundle.appendingPathComponent("model.mil"))
        try Data([1]).write(to: diarizer.appendingPathComponent(ModelNames.Nemotron3.silenceEmbeddingFile))
        #expect(AudioRuntimeCapabilities.cachedModels(in: modelCache, speechModelsIn: speechCache).isEmpty)

        let marker = diarizer.appendingPathComponent(ModelNames.Nemotron3.weightsVersionFile)
        try Data(ModelNames.Nemotron3.weightsVersion.utf8).write(to: marker)
        #expect(AudioRuntimeCapabilities.cachedModels(in: modelCache, speechModelsIn: speechCache)
            == [Repo.nemotron3Diarization.folderName])
    }

    @Test(.enabled(if: AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .ultra), version: .ultra)))
    func offlineParakeetLoadsARealCachedModel() async throws {
        let engine = FluidAudioTranscriptionEngine()
        try await engine.prepare(configuration: EngineConfiguration(offline: true))
        #expect(await engine.isLoaded)
    }
}
