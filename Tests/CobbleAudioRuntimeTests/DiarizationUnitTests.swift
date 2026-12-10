import Foundation
@testable import CobbleMLRuntime
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Diarization Unit")
struct DiarizationUnitTests {
    @Test func untimedDiarizedTextProducesOneUnlabeledCue() {
        let output = FluidAudioTranscriptionEngine.diarizedOutput(
            text: "A speaker without word timings.", duration: 1.75, words: [],
            diarization: .init(probabilities: [0.95, 0.05], frameCount: 1, numSpeakers: 2)
        )
        #expect(output.words.isEmpty)
        #expect(output.segments == [TranscriptSegment(start: 0, end: 1.75, text: output.text)])
        #expect(output.segments.first?.speaker == nil)
    }

    @Test func emptyWordsProduceNoCues() {
        let aligned = align([], frames: [[0.9, 0]])
        #expect(aligned.words.isEmpty)
        #expect(aligned.segments.isEmpty)
    }

    @Test func shortClipRetainsSpeakersIncludingPartialTrailingFrame() {
        // The last two 10 ms frames are averaged over two samples.
        let frames: [[Float]] = Array(repeating: [0, 0.9], count: 8) + [[0.9, 0], [0.9, 0]]
        let aligned = align([word("First", at: 0), word("Second", at: 0.08)], frames: frames)
        #expect(aligned.segments.map(\.text) == ["First", "Second"])
        #expect(aligned.segments.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01"])
    }

    @Test func distantSilenceUsesPreviousSpeaker() {
        let frames: [[Float]] =
            Array(repeating: [0.9, 0], count: 200)
            + Array(repeating: [0, 0.9], count: 200)
            + Array(repeating: [0, 0], count: 160)
        let aligned = align([word("One", at: 0), word("Two", at: 3), word("Three", at: 5.2)], frames: frames)
        #expect(aligned.words.map(\.speaker) == ["SPEAKER_00", "SPEAKER_01", "SPEAKER_01"])
    }

    @Test func tiedProbabilitiesChooseLowerSlotAndIgnoreThresholdEquality() {
        let frames = activityFrames([[0, 0.9], [0.5, 0], [0.8, 0.8], [0, 0.9]])
        let words = [word("First", at: 0), word("Quiet", at: 0.08), word("Tie", at: 0.16), word("Last", at: 0.24)]
        #expect(align(words, frames: frames).words.map(\.speaker) == [
            "SPEAKER_00", "SPEAKER_00", "SPEAKER_01", "SPEAKER_00"
        ])
    }

    @Test func equidistantActivityUsesEarlierFrame() {
        let frames = activityFrames([[0.7, 0], [0, 0], [0, 0.9]])
        let aligned = align([word("First", at: 0), word("Gap", at: 0.08), word("Last", at: 0.16)], frames: frames)
        #expect(aligned.words.map(\.speaker) == ["SPEAKER_00", "SPEAKER_00", "SPEAKER_01"])
    }

    @Test func sequentialLabelsFollowFirstAppearanceAcrossSparseSlots() {
        let frames = activityFrames([[0, 0, 0, 0.9], [0, 0.9, 0, 0], [0, 0, 0, 0.9], [0.9, 0, 0, 0]])
        let words = [word("A", at: 0), word("B", at: 0.08), word("C", at: 0.16), word("D", at: 0.24)]
        #expect(align(words, frames: frames).words.map(\.speaker) == [
            "SPEAKER_00", "SPEAKER_01", "SPEAKER_00", "SPEAKER_02"
        ])
    }

    @Test func briefActivityIsDroppedWhenAnotherSlotQualifies() {
        var frames = Array(repeating: [Float(0.8), 0], count: 200)
        frames.replaceSubrange(8..<16, with: Array(repeating: [0.8, 0.99], count: 8))
        let aligned = align([word("Before", at: 0), word("During", at: 0.08)], frames: frames)
        #expect(aligned.words.map(\.speaker) == ["SPEAKER_00", "SPEAKER_00"])
    }

    @Test func defaultTranscriptionKeepsPlainOutput() async throws {
        let directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-diarization-unit")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: url, durationSeconds: 0.5)
        let segment = TranscriptSegment(start: 0, end: 0.5, text: "Hello.")
        let output = RawTranscriptionOutput(text: "Hello.", duration: 0.5, segments: [segment])
        let engine = RecordingFixtureEngine(output: output)
        let result = try await TranscriptionService(engine: engine, temporaryRoot: directory).transcribeFile(at: url)
        #expect(engine.recordedConfigurations == [.init(), .init()])
        #expect(result.text == output.text)
        #expect(result.segments == nil)
        #expect(result.words == nil)
    }

    private func align(_ words: [TranscriptWord], frames: [[Float]]) -> AlignedSpeakerTranscript {
        SpeakerAligner.align(
            words: words,
            probabilities10ms: frames.flatMap { $0 },
            frameCount: frames.count,
            numSpeakers: frames.first?.count ?? 0,
            duration: Double(frames.count) * 0.01
        )
    }

    private func activityFrames(_ frames80ms: [[Float]]) -> [[Float]] {
        frames80ms.flatMap { Array(repeating: $0, count: 8) }
    }

    private func word(_ text: String, at start: Double) -> TranscriptWord {
        TranscriptWord(word: text, start: start, end: start + 0.05)
    }
}
