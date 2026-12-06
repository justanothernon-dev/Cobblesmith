import Foundation
import SmithCore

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

/// Filter criteria for `cobble memos list` and `cobble memos search`.
public struct VoiceMemoListFilter: Sendable, Equatable {
    public let folder: String?
    public let since: Date?
    public let includeDeleted: Bool
    public let limit: Int?
    public let all: Bool
    public let query: String?
    public let view: OutputView

    public init(
        folder: String? = nil,
        since: Date? = nil,
        includeDeleted: Bool = false,
        limit: Int? = nil,
        all: Bool = false,
        query: String? = nil,
        view: OutputView = .summary
    ) {
        self.folder = folder
        self.since = since
        self.includeDeleted = includeDeleted
        self.limit = limit
        self.all = all
        self.query = query
        self.view = view
    }
}

/// Compact summary item returned by `cobble memos list` and `cobble memos search`.
public struct VoiceMemoSummary: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["local"]
    public let id: String
    public let uniqueId: String?
    public let title: String
    public let date: Date?
    public let duration: Double?
    public let folder: String?
    public let deleted: Bool
    public let local: Bool
    public let hasEmbeddedTranscript: Bool?

    public init(
        id: String,
        uniqueId: String? = nil,
        title: String,
        date: Date? = nil,
        duration: Double? = nil,
        folder: String? = nil,
        deleted: Bool = false,
        local: Bool,
        hasEmbeddedTranscript: Bool? = nil
    ) {
        self.id = id
        self.uniqueId = uniqueId
        self.title = title
        self.date = date
        self.duration = duration
        self.folder = folder
        self.deleted = deleted
        self.local = local
        self.hasEmbeddedTranscript = hasEmbeddedTranscript
    }
}

/// Embedded Apple Voice Memos transcript tagged explicitly with `"source": "apple_tsrp"`.
public struct VoiceMemoTranscriptResult: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedEmptyKeys: Set<String> = ["text", "segments"]
    public let id: String
    public let title: String?
    public let source: String
    public let locale: String?
    public let text: String
    public let characters: Int
    public let segments: [TranscriptSegment]

    public init(
        id: String,
        title: String? = nil,
        source: String = "apple_tsrp",
        locale: String? = nil,
        text: String,
        segments: [TranscriptSegment] = []
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.locale = locale
        self.text = text
        self.characters = text.count
        self.segments = segments
    }
}

/// Receipt returned by `cobble memos export`.
public struct VoiceMemoExportResult: Codable, Sendable, Equatable {
    public let id: String
    public let title: String?
    public let saved: String
    public let bytes: Int
    public let mimeType: String?

    public init(
        id: String,
        title: String? = nil,
        saved: String,
        bytes: Int,
        mimeType: String? = nil
    ) {
        self.id = id
        self.title = title
        self.saved = saved
        self.bytes = bytes
        self.mimeType = mimeType
    }
}
