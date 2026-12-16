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

/// Mailbox filter accepted by `cobble phone voicemail list`.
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

/// Voicemail item emitted by `cobble phone voicemail list` and `cobble phone voicemail get`.
public struct VoicemailItem: Codable, Sendable, Equatable {
    public let id: String
    public let date: Date
    public let durationSeconds: Double
    public let sender: PhoneParticipant
    public let kind: VoicemailKind
    public let mailbox: VoicemailMailbox?
    public let unread: Bool?
    public let hasTranscript: Bool
    public let hasAudio: Bool
    public let transcriptSnippet: String?
    public let callId: String?
    public let recipient: String?
    public let transcript: String?

    public init(
        id: String,
        date: Date,
        durationSeconds: Double,
        sender: PhoneParticipant,
        kind: VoicemailKind,
        mailbox: VoicemailMailbox? = nil,
        unread: Bool? = nil,
        hasTranscript: Bool,
        hasAudio: Bool,
        transcriptSnippet: String? = nil,
        callId: String? = nil,
        recipient: String? = nil,
        transcript: String? = nil
    ) {
        self.id = id
        self.date = date
        self.durationSeconds = PhoneDuration.roundedSeconds(durationSeconds)
        self.sender = sender
        self.kind = kind
        self.mailbox = mailbox == .inbox ? nil : mailbox
        self.unread = unread == true ? true : nil
        self.hasTranscript = hasTranscript
        self.hasAudio = hasAudio
        self.transcriptSnippet = transcriptSnippet
        self.callId = callId
        self.recipient = recipient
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
