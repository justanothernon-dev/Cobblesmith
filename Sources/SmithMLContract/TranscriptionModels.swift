import Foundation
import SmithCore

/// A single word with start/end timestamps in seconds and optional anonymous speaker label.
public struct TranscriptWord: Codable, Sendable, Equatable {
    public let word: String
    public let start: Double
    public let end: Double
    public let speaker: String?

    public init(word: String, start: Double, end: Double, speaker: String? = nil) {
        self.word = word
        self.start = start
        self.end = end
        self.speaker = speaker
    }
}

/// A timed transcript segment with optional anonymous speaker label.
public struct TranscriptSegment: Codable, Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let text: String
    public let speaker: String?

    public init(start: Double, end: Double, text: String, speaker: String? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
}

/// Rounds a duration in seconds to one decimal place without emitting `-0.0`.
public func roundedDurationSeconds(_ seconds: Double) -> Double {
    let rounded = (seconds * 10).rounded() / 10
    return rounded == 0 ? 0 : rounded
}

/// One result item emitted in the `cobble transcribe` results array.
public struct TranscriptionResultItem: Codable, Sendable, Equatable {
    public let file: String
    public let memoId: String?
    public let voicemailId: String?
    public let title: String?
    public let text: String?
    public let durationSeconds: Double?
    public let segments: [TranscriptSegment]?
    public let words: [TranscriptWord]?
    public let saved: [String]?
    public let error: SmithErrorPayload?

    public init(
        file: String,
        memoId: String? = nil,
        voicemailId: String? = nil,
        title: String? = nil,
        text: String? = nil,
        durationSeconds: Double? = nil,
        segments: [TranscriptSegment]? = nil,
        words: [TranscriptWord]? = nil,
        saved: [String]? = nil,
        error: SmithErrorPayload? = nil
    ) {
        self.file = file
        self.memoId = memoId
        self.voicemailId = voicemailId
        self.title = title
        self.text = text
        self.durationSeconds = durationSeconds.map(roundedDurationSeconds)
        self.segments = segments
        self.words = words
        self.saved = saved
        self.error = error?.withoutBuildInfo
    }
}

/// Supported export formats for `cobble transcribe --format`.
public enum TranscriptExportFormat: String, Codable, Sendable, CaseIterable {
    case json
    case txt
    case srt
    case vtt
    case all
}

/// Behavioral options for a transcription run.
public struct TranscriptionOptions: Sendable, Equatable {
    public static let defaultSpillThreshold = 8_000

    public let includeTimestamps: Bool
    public let includeWords: Bool
    public let offline: Bool
    public let diarize: Bool
    public let inline: Bool
    public let format: TranscriptExportFormat?
    public let outPath: String?
    public let outDir: String?
    public let spillThreshold: Int
    public let cacheDirectoryURL: URL?
    public let language: String?

    public init(
        includeTimestamps: Bool = false,
        includeWords: Bool = false,
        offline: Bool = false,
        diarize: Bool = false,
        inline: Bool = false,
        format: TranscriptExportFormat? = nil,
        outPath: String? = nil,
        outDir: String? = nil,
        spillThreshold: Int = TranscriptionOptions.defaultSpillThreshold,
        cacheDirectoryURL: URL? = nil,
        language: String? = nil
    ) {
        self.includeTimestamps = includeTimestamps
        self.includeWords = includeWords
        self.offline = offline
        self.diarize = diarize
        self.inline = inline
        self.format = format
        self.outPath = outPath
        self.outDir = outDir
        self.spillThreshold = spillThreshold
        self.cacheDirectoryURL = cacheDirectoryURL
        self.language = language
    }
}

/// Result of transcribing one or more inputs in order.
public struct TranscriptionBatchResult: Sendable, Equatable {
    public let items: [TranscriptionResultItem]
    public let partialFailure: Bool

    public init(items: [TranscriptionResultItem], partialFailure: Bool) {
        self.items = items
        self.partialFailure = partialFailure
    }
}

/// Raw transcript output returned by a `TranscriptionEngine` implementation.
public struct RawTranscriptionOutput: Codable, Sendable, Equatable {
    public let text: String
    public let duration: Double
    public let words: [TranscriptWord]
    public let segments: [TranscriptSegment]

    public init(
        text: String,
        duration: Double,
        words: [TranscriptWord] = [],
        segments: [TranscriptSegment] = []
    ) {
        self.text = text
        self.duration = duration
        self.words = words
        self.segments = segments
    }
}
