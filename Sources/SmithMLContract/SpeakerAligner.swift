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
    private static let downsampleFactor = 8
    private static let activityThreshold: Float = 0.5
    private static let minimumActiveFrames = 25
    private static let searchFrames = 12
    private static let maxSmoothGapSeconds = 0.35

    public static func align(
        words: [TranscriptWord],
        probabilities10ms: [Float],
        frameCount: Int,
        numSpeakers: Int = 8,
        duration _: Double
    ) -> AlignedSpeakerTranscript {
        guard !words.isEmpty else { return AlignedSpeakerTranscript(words: [], segments: []) }

        let (frameSpeakers, hasQualifiedSpeakers) = bestSpeakersByFrame(
            probabilities10ms, frameCount: frameCount, numSpeakers: numSpeakers
        )
        var previousSlot = 0
        let rawSlots = words.map { word -> Int in
            let slot = nearestSpeaker(to: word.start, in: frameSpeakers) ?? previousSlot
            previousSlot = slot
            return slot
        }
        let smoothedSlots = hasQualifiedSpeakers ? smoothWordSlots(rawSlots, words: words) : rawSlots

        var labels: [Int: String] = [:]
        let attributedWords = zip(words, smoothedSlots).map { word, slot in
            let label = labels[slot] ?? String(format: "SPEAKER_%02d", labels.count)
            labels[slot] = label
            return TranscriptWord(word: word.word, start: word.start, end: word.end, speaker: label)
        }
        let segments = TranscriptSegment.group(words: attributedWords)
        return AlignedSpeakerTranscript(words: attributedWords, segments: segments)
    }

    /// Snaps isolated 1-word mid-sentence flips and 1-word punctuation-boundary jitter onto surrounding turns.
    private static func smoothWordSlots(_ slots: [Int], words: [TranscriptWord]) -> [Int] {
        guard slots.count >= 3 else { return slots }
        var result = slots
        for index in 1..<(slots.count - 1) {
            let prev = result[index - 1]
            let curr = result[index]
            let next = result[index + 1]
            guard curr != prev || curr != next else { continue }
            let gapBefore = words[index].start - words[index - 1].end
            let gapAfter = words[index + 1].start - words[index].end
            if prev == next, curr != prev,
               !endsSentence(words[index - 1]), !endsSentence(words[index]),
               gapBefore <= maxSmoothGapSeconds, gapAfter <= maxSmoothGapSeconds {
                result[index] = prev
            } else if curr == next, curr != prev,
                      index >= 2, result[index - 2] == prev,
                      !endsSentence(words[index - 1]), endsSentence(words[index]),
                      gapBefore <= maxSmoothGapSeconds {
                result[index] = prev
            } else if curr == prev, curr != next,
                      index + 2 < slots.count, result[index + 2] == next,
                      endsSentence(words[index - 1]), !endsSentence(words[index]),
                      gapAfter <= maxSmoothGapSeconds {
                result[index] = next
            }
        }
        return result
    }

    private static func endsSentence(_ word: TranscriptWord) -> Bool {
        guard let last = word.word.last else { return false }
        return ".?!".contains(last)
    }

    private static func bestSpeakersByFrame(
        _ probabilities: [Float], frameCount: Int, numSpeakers: Int
    ) -> (frames: [Int?], hasQualifiedSpeakers: Bool) {
        guard frameCount > 0, numSpeakers > 0 else { return ([], false) }
        let inputFrames = min(frameCount, probabilities.count / numSpeakers)
        var averages: [Float] = []
        var activity = [Int](repeating: 0, count: numSpeakers)
        for start in stride(from: 0, to: inputFrames, by: downsampleFactor) {
            let end = min(start + downsampleFactor, inputFrames)
            for slot in 0..<numSpeakers {
                var sum: Float = 0
                for frame in start..<end {
                    sum += probabilities[frame * numSpeakers + slot]
                }
                let average = sum / Float(end - start)
                averages.append(average)
                if average > activityThreshold {
                    activity[slot] += 1
                }
            }
        }

        let qualified = activity.indices.filter { activity[$0] >= minimumActiveFrames }
        let eligibleSlots = qualified.isEmpty ? Array(activity.indices) : qualified
        let frames = stride(from: 0, to: averages.count, by: numSpeakers).map { offset -> Int? in
            var bestSlot: Int?
            var bestProbability = activityThreshold
            for slot in eligibleSlots where averages[offset + slot] > bestProbability {
                bestSlot = slot
                bestProbability = averages[offset + slot]
            }
            return bestSlot
        }
        return (frames, !qualified.isEmpty)
    }

    private static func nearestSpeaker(to start: Double, in frames: [Int?]) -> Int? {
        guard !frames.isEmpty else { return nil }
        // 80 ms frames, clamped to the available timeline.
        let frame = start > 0 ? Int(min(start * 12.5, Double(frames.count - 1))) : 0
        if let slot = frames[frame] { return slot }
        for distance in 1...searchFrames {
            let earlier = frame - distance
            if earlier >= 0, let slot = frames[earlier] { return slot }
            let later = frame + distance
            if later < frames.count, let slot = frames[later] { return slot }
        }
        return nil
    }
}

extension TranscriptSegment {
    public static func group(words: [TranscriptWord]) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var cue: [TranscriptWord] = []
        func flushCue() {
            guard let first = cue.first, let last = cue.last else { return }
            let cueText = cue.map(\.word).joined(separator: " ")
            segments.append(TranscriptSegment(start: first.start, end: last.end, text: cueText, speaker: first.speaker))
            cue.removeAll(keepingCapacity: true)
        }

        for word in words {
            if let first = cue.first, let last = cue.last,
               word.speaker != first.speaker || cue.count >= 25 || word.start - last.end > 1
                   || word.end - first.start > 12 {
                flushCue()
            }
            cue.append(word)
            if let lastCharacter = word.word.last, ".?!".contains(lastCharacter) {
                flushCue()
            }
        }
        flushCue()
        return segments
    }
}
