import CoreMedia
import Foundation
import SmithCore
import Speech
import Testing
@testable import CobbleVoiceMemos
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

    @Test func directSwiftAPIRejectsDiarizationWithTypedError() {
        let error = #expect(throws: SmithError.self) {
            try AppleSpeechTranscriptionEngine.validate(configuration: .init(offline: false, diarize: true))
        }
        #expect(error?.code == "apple_diarization_unsupported")
        #expect(error?.exitCode == .usageError)
    }
}
