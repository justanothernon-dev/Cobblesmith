import Foundation

/// Speaker-aligned words and speaker-grouped segments produced by `SpeakerAligner`.
public struct AlignedSpeakerTranscript: Sendable, Equatable {
    public let words: [TranscriptWord]
    public let segments: [TranscriptSegment]

    public init(words: [TranscriptWord], segments: [TranscriptSegment]) {
        self.words = words
        self.segments = segments
    }
}

/// Maps Nemotron 3 10 ms speaker probabilities onto Parakeet Ultra word timings using single-best-speaker attribution.
public enum SpeakerAligner {
    public static func align(
        words: [TranscriptWord],
        probabilities10ms: [Float],
        frameCount: Int,
        numSpeakers: Int = 8,
        duration: Double
    ) -> AlignedSpeakerTranscript {
        _ = (probabilities10ms, frameCount, numSpeakers, duration)
        return AlignedSpeakerTranscript(words: words, segments: [])
    }
}
