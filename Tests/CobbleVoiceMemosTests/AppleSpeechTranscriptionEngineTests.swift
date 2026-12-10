import CoreMedia
import Foundation
import SmithCore
import SmithTestSupport
import Speech
import Testing
@testable import SmithMLContract

struct AppleSpeechTranscriptionEngineTests {
    private static let enUS = Locale(identifier: "en_US")

    @Test(arguments: [false, true])
    func offlineRequiresInstalledAssets(downloading: Bool) async {
        let error = await #expect(throws: SmithError.self) {
            try await AppleSpeechTranscriptionEngine.prepareAssets(
                status: downloading ? .downloading : .supported, locale: Self.enUS, offline: true
            ) {
                Issue.record("Offline preparation must not request installation.")
                return true
            }
        }
        #expect(error?.code == "offline_model_unavailable")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
        #expect(error?.remediation?.contains("without --offline") == true)
    }

    @Test func offlineAcceptsInstalledAssets() async throws {
        try await AppleSpeechTranscriptionEngine.prepareAssets(
            status: .installed, locale: Self.enUS, offline: true
        ) {
            Issue.record("Installed assets require no download.")
            return false
        }
    }

    @Test func frameworkInstallErrorsBecomeActionableSmithErrors() async {
        let error = await #expect(throws: SmithError.self) {
            try await AppleSpeechTranscriptionEngine.prepareAssets(
                status: .supported, locale: Self.enUS, offline: false
            ) {
                throw NSError(domain: "FixtureSpeechError", code: 42)
            }
        }
        #expect(error?.code == "apple_speech_assets_unavailable")
        #expect(error?.remediation?.contains("--engine fluid") == true)
        #expect(error?.message.contains("FixtureSpeechError") == false)
    }

    @Test func nativeTimeRangesBecomeWordTimesInSeconds() {
        var first = AttributedString(" Ready")
        first.audioTimeRange = CMTimeRange(
            start: CMTime(value: 1, timescale: 4), duration: CMTime(value: 2, timescale: 4)
        )
        var second = AttributedString(" now.")
        second.audioTimeRange = CMTimeRange(
            start: CMTime(value: 3, timescale: 4), duration: CMTime(value: 1, timescale: 4)
        )
        let untimed = AttributedString("Untimed.")
        #expect(AppleSpeechTranscriptionEngine.timedWords(in: untimed + first + second) == [
            TranscriptWord(word: "Ready", start: 0.25, end: 0.75),
            TranscriptWord(word: "now.", start: 0.75, end: 1)
        ])
    }

    @Test func joiningFinalizedPartsPreservesSpacesWithoutGluingWords() {
        var joined = ""
        AppleSpeechTranscriptionEngine.appendTranscriptPart("First sentence.", to: &joined)
        AppleSpeechTranscriptionEngine.appendTranscriptPart("Second sentence.", to: &joined)
        AppleSpeechTranscriptionEngine.appendTranscriptPart(" Third sentence.", to: &joined)
        #expect(joined == "First sentence. Second sentence. Third sentence.")
    }

    @Test(arguments: [
        (["こんにちは。", "元気ですか"], "こんにちは。元気ですか"),
        (["今天天气很好", "我们走吧"], "今天天气很好我们走吧"),
        (["Hello", ", world", "."], "Hello, world."),
        (["See (", "page two", ")"], "See (page two)"),
        (["안녕하세요", "반갑습니다"], "안녕하세요 반갑습니다")
    ])
    func joiningAddsNoSpaceAroundCJKOrBeforeClosingPunctuation(parts: [String], expected: String) {
        var joined = ""
        for part in parts { AppleSpeechTranscriptionEngine.appendTranscriptPart(part, to: &joined) }
        #expect(joined == expected)
    }

    @Test func shiftsOnlyTheStartOffsetTheInputDoesNotAlreadyCarry() {
        #expect(AppleSpeechTranscriptionEngine.missingOffset(assetStart: 2, firstInputStart: 0) == 2)
        #expect(AppleSpeechTranscriptionEngine.missingOffset(assetStart: 2, firstInputStart: nil) == 2)
        #expect(AppleSpeechTranscriptionEngine.missingOffset(assetStart: 2, firstInputStart: 2) == 0)
        #expect(AppleSpeechTranscriptionEngine.missingOffset(assetStart: 0, firstInputStart: 0) == 0)
    }

    @Test func languageIsAcceptedByAppleAndRefusedByFluid() throws {
        let configuration = EngineConfiguration(language: "en-US")
        try TranscriptionEngineKind.apple.validate(configuration: configuration)
        let error = #expect(throws: SmithError.self) {
            try TranscriptionEngineKind.fluid.validate(configuration: configuration)
        }
        #expect(error?.exitCode == .usageError)
    }

    @Test("Both service entry points check the file, prepare, and hand over the original file with its language")
    func serviceHandsTheOriginalFileToADirectEngine() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-apple-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: audio, durationSeconds: 0.2)
        let engine = RecordingDirectEngine()
        let service = TranscriptionService(engine: engine, temporaryRoot: directory)
        let options = TranscriptionOptions(language: "ja-JP")
        _ = try await service.transcribeFile(at: audio, options: options)
        _ = try await service.transcribeResolvedAudio(
            at: audio, source: .init(memoId: "memo"), options: options
        )
        #expect(await engine.calls == [
            "prepare ja-JP", "file clip.wav ja-JP", "prepare ja-JP", "file clip.wav ja-JP"
        ])

        let text = directory.appendingPathComponent("notes.wav")
        try Data("not audio".utf8).write(to: text)
        for (url, code) in [(text, "unsupported_media"), (directory.appendingPathComponent("gone.wav"),
                                                          "file_not_found")] {
            let error = await #expect(throws: SmithError.self) {
                try await service.transcribeFile(at: url, options: options)
            }
            #expect(error?.code == code)
        }
        #expect(await engine.calls.count == 4)
    }

    @Test func directSwiftAPIRejectsDiarizationWithTypedError() {
        let error = #expect(throws: SmithError.self) {
            try AppleSpeechTranscriptionEngine.validate(configuration: .init(offline: false, diarize: true))
        }
        #expect(error?.code == "apple_diarization_unsupported")
        #expect(error?.exitCode == .usageError)
    }
}

private actor RecordingDirectEngine: DirectAssetTranscriptionEngine {
    private(set) var calls: [String] = []

    func prepare(configuration: EngineConfiguration) {
        calls.append("prepare \(configuration.language ?? "-")")
    }

    func transcribe(fileAt url: URL, configuration: EngineConfiguration) -> RawTranscriptionOutput {
        calls.append("file \(url.lastPathComponent) \(configuration.language ?? "-")")
        return RawTranscriptionOutput(text: "ok", duration: 0.2, words: [], segments: [])
    }

    func transcribe(
        stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration
    ) -> RawTranscriptionOutput {
        Issue.record("A direct engine is never handed staged PCM by the service.")
        return transcribe(fileAt: stagedPCMURL, configuration: configuration)
    }
}
