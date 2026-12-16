import Foundation
import SmithCore
import SmithMLContract

/// Internal record returned by a `VoiceMemosStore` implementation.
public struct VoiceMemoRecord: Sendable, Equatable {
    public let id: String
    public let uniqueId: String?
    public let title: String
    public let date: Date?
    public let duration: Double?
    public let folder: String?
    public let isDeleted: Bool
    public let localAudioURL: URL?
    public let localAudioSize: Int?
    public let hasEmbeddedTranscript: Bool?

    public var isLocal: Bool {
        localAudioURL != nil && (localAudioSize ?? 0) > 0
    }

    public init(
        id: String,
        uniqueId: String? = nil,
        title: String,
        date: Date? = nil,
        duration: Double? = nil,
        folder: String? = nil,
        isDeleted: Bool = false,
        localAudioURL: URL? = nil,
        localAudioSize: Int? = nil,
        hasEmbeddedTranscript: Bool? = nil
    ) {
        self.id = id
        self.uniqueId = uniqueId
        self.title = title
        self.date = date
        self.duration = duration
        self.folder = folder
        self.isDeleted = isDeleted
        self.localAudioURL = localAudioURL
        self.localAudioSize = localAudioSize
        self.hasEmbeddedTranscript = hasEmbeddedTranscript
    }
}

/// Filter criteria for `cobble memos list`.
public struct VoiceMemoListFilter: Sendable, Equatable {
    public static let defaultLimit = 25

    public let folder: String?
    public let since: Date?
    public let includeDeleted: Bool
    public let limit: Int?
    public let all: Bool
    public let query: String?

    public init(
        folder: String? = nil,
        since: Date? = nil,
        includeDeleted: Bool = false,
        limit: Int? = VoiceMemoListFilter.defaultLimit,
        all: Bool = false,
        query: String? = nil
    ) {
        self.folder = folder
        self.since = since
        self.includeDeleted = includeDeleted
        self.limit = limit
        self.all = all
        self.query = query
    }
}

/// Compact item returned by `cobble memos list`.
public struct VoiceMemoSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let date: Date?
    public let durationSeconds: Double?
    public let folder: String?
    public let deleted: Bool?
    public let local: Bool
    public let hasTranscript: Bool?

    public init(
        id: String,
        title: String,
        date: Date? = nil,
        durationSeconds: Double? = nil,
        folder: String? = nil,
        deleted: Bool = false,
        local: Bool,
        hasTranscript: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds.map(roundedDurationSeconds)
        self.folder = folder
        self.deleted = deleted ? true : nil
        self.local = local
        self.hasTranscript = hasTranscript
    }
}

/// Embedded Apple Voice Memos transcript text and timed segments read from TSRP.
public struct VoiceMemoEmbeddedTranscript: Sendable, Equatable {
    public let text: String
    public let segments: [TranscriptSegment]

    public init(text: String, segments: [TranscriptSegment] = []) {
        self.text = text
        self.segments = segments
    }
}

/// Recording metadata and optional inline Apple embedded transcript returned by `cobble memos get`.
public struct VoiceMemoDetail: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let date: Date?
    public let durationSeconds: Double?
    public let folder: String?
    public let deleted: Bool?
    public let local: Bool
    public let hasTranscript: Bool?
    public let transcript: String?
    public let segments: [TranscriptSegment]?

    public init(
        id: String,
        title: String,
        date: Date? = nil,
        durationSeconds: Double? = nil,
        folder: String? = nil,
        deleted: Bool = false,
        local: Bool,
        hasTranscript: Bool? = nil,
        transcript: String? = nil,
        segments: [TranscriptSegment]? = nil
    ) {
        self.id = id
        self.title = title
        self.date = date
        self.durationSeconds = durationSeconds.map(roundedDurationSeconds)
        self.folder = folder
        self.deleted = deleted ? true : nil
        self.local = local
        self.hasTranscript = hasTranscript
        self.transcript = (transcript?.isEmpty == false) ? transcript : nil
        self.segments = (segments?.isEmpty == false) ? segments : nil
    }
}

/// Receipt returned by `cobble memos export`.
public struct VoiceMemoExportResult: Codable, Sendable, Equatable {
    public let id: String
    public let title: String?
    public let path: String
    public let bytes: Int
    public let mimeType: String?

    public init(
        id: String,
        title: String? = nil,
        path: String,
        bytes: Int,
        mimeType: String? = nil
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.bytes = bytes
        self.mimeType = mimeType
    }
}
