import Foundation
import SmithCore

/// Call direction derived from `ZORIGINATED` and `ZANSWERED`.
public enum CallDirection: String, Codable, Sendable, Equatable, CaseIterable {
    case incoming
    case outgoing
    case missed
}

/// Normalized call provider bucket derived from `ZSERVICE_PROVIDER`.
public enum CallServiceKind: String, Codable, Sendable, Equatable, CaseIterable {
    case telephony
    case facetime
    case other
}

/// Call media classification derived from `ZCALLTYPE` bitmasks.
public enum CallMediaKind: String, Codable, Sendable, Equatable, CaseIterable {
    case audio
    case video
    case unknown
}

/// Resolves macOS Call History store paths relative to `SmithPaths.homeDirectoryURL()`.
public enum CallsStorePaths {
    public static func defaultDatabaseURL(homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()) -> URL {
        homeDirectoryURL
            .appendingPathComponent("Library/Application Support/CallHistoryDB", isDirectory: true)
            .appendingPathComponent("CallHistory.storedata")
    }
}

/// Single Call record emitted by `cobble calls list` and `cobble calls get`.
public struct CallRecordItem: Codable, Sendable, Equatable {
    public let id: String
    public let date: Date
    public let duration: Double
    public let direction: CallDirection
    public let service: CallServiceKind
    public let media: CallMediaKind
    public let participants: [PhoneParticipant]
    public let unread: Bool?
    public let hasVoicemail: Bool?
    public let serviceProvider: String?
    public let isoCountryCode: String?
    public let location: String?
    public let originatingDevice: String?
    public let junkConfidence: Int?
    public let blockedByExtension: String?
    public let disconnectedCause: Int?
    public let callTypeRaw: Int?

    public init(
        id: String,
        date: Date,
        duration: Double,
        direction: CallDirection,
        service: CallServiceKind,
        media: CallMediaKind,
        participants: [PhoneParticipant],
        unread: Bool? = nil,
        hasVoicemail: Bool? = nil,
        serviceProvider: String? = nil,
        isoCountryCode: String? = nil,
        location: String? = nil,
        originatingDevice: String? = nil,
        junkConfidence: Int? = nil,
        blockedByExtension: String? = nil,
        disconnectedCause: Int? = nil,
        callTypeRaw: Int? = nil
    ) {
        self.id = id
        self.date = date
        self.duration = duration
        self.direction = direction
        self.service = service
        self.media = media
        self.participants = participants
        self.unread = unread == true ? true : nil
        self.hasVoicemail = hasVoicemail == true ? true : nil
        self.serviceProvider = serviceProvider
        self.isoCountryCode = isoCountryCode
        self.location = location
        self.originatingDevice = originatingDevice
        self.junkConfidence = junkConfidence
        self.blockedByExtension = blockedByExtension
        self.disconnectedCause = disconnectedCause
        self.callTypeRaw = callTypeRaw
    }
}

/// Passive `cobble doctor` payload for the `calls` domain.
public struct CallsDoctorDiagnostic: Codable, Sendable, Equatable {
    public let fullDiskAccess: String
    public let storePresent: Bool
    public let walMode: Bool
    public let shmPresent: Bool
    public let walBytes: Int64?
    public let storeUpdatedAt: Date?
    public let stale: Bool
    public let schemaSupported: Bool?
    public let newestCallAt: Date?

    public init(
        fullDiskAccess: String,
        storePresent: Bool,
        walMode: Bool,
        shmPresent: Bool,
        walBytes: Int64? = nil,
        storeUpdatedAt: Date? = nil,
        stale: Bool = false,
        schemaSupported: Bool? = nil,
        newestCallAt: Date? = nil
    ) {
        self.fullDiskAccess = fullDiskAccess
        self.storePresent = storePresent
        self.walMode = walMode
        self.shmPresent = shmPresent
        self.walBytes = walBytes
        self.storeUpdatedAt = storeUpdatedAt
        self.stale = stale
        self.schemaSupported = schemaSupported
        self.newestCallAt = newestCallAt
    }
}
