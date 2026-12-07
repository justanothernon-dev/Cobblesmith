import Foundation
import SmithCore

/// Voicemail media and provider classification derived from `ZPROVIDER` and `ZMESSAGETYPE`.
public enum VoicemailKind: String, Codable, Sendable, Equatable, CaseIterable {
    case carrier
    case facetimeAudio = "facetime_audio"
    case facetimeVideo = "facetime_video"
    case unknown
}

/// Phone app Voicemail Mailbox bucket stored in `ZMAILBOXTYPE` / `ZMAILBOXTYPEV2`.
public enum VoicemailMailbox: String, Codable, Sendable, Equatable, CaseIterable {
    case inbox
    case blocked
    case deleted
    case unknown
}

/// Mailbox filter accepted by `cobble voicemail list` and `cobble voicemail search`.
public enum VoicemailMailboxFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case inbox
    case blocked
    case deleted
    case all
}

/// Resolves `facetimemessagestored` Data Store paths relative to `SmithPaths.homeDirectoryURL()`.
public enum VoicemailStorePaths {
    public static func defaultDataStoreURL(homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()) -> URL {
        homeDirectoryURL
            .appendingPathComponent(
                "Library/Group Containers/group.com.apple.FaceTime/com.apple.facetimemessagestored/Data Store",
                isDirectory: true
            )
    }

    public static func databaseURL(in dataStoreURL: URL) -> URL {
        dataStoreURL.appendingPathComponent("FaceTimeMessageStore-local.sqlitedb")
    }

    public static func assetsDirectoryURL(in dataStoreURL: URL) -> URL {
        dataStoreURL.appendingPathComponent("Assets", isDirectory: true)
    }
}

/// Single segment inside a decoded Apple Voicemail **Embedded Transcript**.
public struct VoicemailTranscriptSegment: Codable, Sendable, Equatable {
    public let text: String
    public let confidence: Double?

    public init(text: String, confidence: Double? = nil) {
        self.text = text
        self.confidence = confidence
    }
}

/// Inline transcript embedded inside `cobble voicemail get --view full`.
public struct VoicemailInlineTranscript: Codable, Sendable, Equatable {
    public let source: String
    public let text: String
    public let confidence: Double?
    public let segments: [VoicemailTranscriptSegment]?
    public let segmentsTruncated: Bool?

    public init(
        source: String = VoicemailSchemaConstants.transcriptSource,
        text: String,
        confidence: Double? = nil,
        segments: [VoicemailTranscriptSegment]? = nil,
        segmentsTruncated: Bool? = nil
    ) {
        self.source = source
        self.text = text
        self.confidence = confidence
        self.segments = segments
        self.segmentsTruncated = segmentsTruncated == true ? true : nil
    }
}

/// Standalone transcript item emitted by `cobble voicemail transcript <id>`.
public struct VoicemailTranscriptItem: Codable, Sendable, Equatable {
    public let id: String
    public let source: String
    public let text: String
    public let characters: Int
    public let confidence: Double?
    public let segments: [VoicemailTranscriptSegment]?
    public let segmentsTruncated: Bool?

    public init(
        id: String,
        source: String = VoicemailSchemaConstants.transcriptSource,
        text: String,
        characters: Int,
        confidence: Double? = nil,
        segments: [VoicemailTranscriptSegment]? = nil,
        segmentsTruncated: Bool? = nil
    ) {
        self.id = id
        self.source = source
        self.text = text
        self.characters = characters
        self.confidence = confidence
        self.segments = segments
        self.segmentsTruncated = segmentsTruncated == true ? true : nil
    }
}

/// Voicemail item emitted by `cobble voicemail list`, `search`, and `get`.
public struct VoicemailItem: Codable, Sendable, Equatable {
    public let id: String
    public let date: Date
    public let modifiedAt: Date?
    public let duration: Double
    public let sender: PhoneParticipant
    public let kind: VoicemailKind
    public let mailbox: VoicemailMailbox
    public let unread: Bool?
    public let hasTranscript: Bool
    public let hasAudio: Bool
    public let transcriptSnippet: String?
    public let fileType: String?
    public let mimeType: String?
    public let callId: String?
    public let recipient: String?
    public let transcriptionStatus: Int?
    public let transcriptType: String?
    public let transcript: VoicemailInlineTranscript?

    public init(
        id: String,
        date: Date,
        modifiedAt: Date? = nil,
        duration: Double,
        sender: PhoneParticipant,
        kind: VoicemailKind,
        mailbox: VoicemailMailbox,
        unread: Bool? = nil,
        hasTranscript: Bool,
        hasAudio: Bool,
        transcriptSnippet: String? = nil,
        fileType: String? = nil,
        mimeType: String? = nil,
        callId: String? = nil,
        recipient: String? = nil,
        transcriptionStatus: Int? = nil,
        transcriptType: String? = nil,
        transcript: VoicemailInlineTranscript? = nil
    ) {
        self.id = id
        self.date = date
        self.modifiedAt = modifiedAt
        self.duration = duration
        self.sender = sender
        self.kind = kind
        self.mailbox = mailbox
        self.unread = unread == true ? true : nil
        self.hasTranscript = hasTranscript
        self.hasAudio = hasAudio
        self.transcriptSnippet = transcriptSnippet
        self.fileType = fileType
        self.mimeType = mimeType
        self.callId = callId
        self.recipient = recipient
        self.transcriptionStatus = transcriptionStatus
        self.transcriptType = transcriptType
        self.transcript = transcript
    }
}

/// Passive `cobble doctor` payload for the `voicemail` domain.
public struct VoicemailDoctorDiagnostic: Codable, Sendable, Equatable {
    public let fullDiskAccess: String
    public let storePresent: Bool
    public let assetsPresent: Bool
    public let walMode: Bool
    public let shmPresent: Bool
    public let walBytes: Int64?
    public let storeUpdatedAt: Date?
    public let stale: Bool
    public let schemaSupported: Bool?
    public let newestVoicemailAt: Date?

    public init(
        fullDiskAccess: String,
        storePresent: Bool,
        assetsPresent: Bool,
        walMode: Bool,
        shmPresent: Bool,
        walBytes: Int64? = nil,
        storeUpdatedAt: Date? = nil,
        stale: Bool = false,
        schemaSupported: Bool? = nil,
        newestVoicemailAt: Date? = nil
    ) {
        self.fullDiskAccess = fullDiskAccess
        self.storePresent = storePresent
        self.assetsPresent = assetsPresent
        self.walMode = walMode
        self.shmPresent = shmPresent
        self.walBytes = walBytes
        self.storeUpdatedAt = storeUpdatedAt
        self.stale = stale
        self.schemaSupported = schemaSupported
        self.newestVoicemailAt = newestVoicemailAt
    }
}
