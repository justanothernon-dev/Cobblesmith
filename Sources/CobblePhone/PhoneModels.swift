import Foundation
import SmithCore

/// Line-1 outcome extras for `cobble calls` and `cobble voicemail`.
public struct PhoneOutcomeExtras: SmithDomainOutcomeExtras, Codable, Sendable, Equatable {
    public let syncedAt: Date?
    public let stoppedEarly: Bool?

    public init(syncedAt: Date? = nil, stoppedEarly: Bool? = nil) {
        self.syncedAt = syncedAt
        self.stoppedEarly = stoppedEarly
    }
}

/// Base64url keyset cursor over `(Core Data timestamp, Z_PK)` ordered newest-first.
public struct PhoneCursor: Sendable, Equatable {
    public let rawTimestamp: Double
    public let rowPK: Int64

    public init(rawTimestamp: Double, rowPK: Int64) {
        self.rawTimestamp = rawTimestamp
        self.rowPK = rowPK
    }

    public func encode() -> String {
        ""
    }

    public static func decode(_ raw: String) throws -> PhoneCursor {
        throw SmithError(code: "unimplemented", message: "PhoneCursor.decode stub")
    }
}

/// Remote participant Handle and passively hydrated Contact Card display name.
public struct PhoneParticipant: Codable, Sendable, Equatable {
    public let handle: String
    public let normalizedHandle: String?
    public let displayName: String?

    public init(handle: String, normalizedHandle: String? = nil, displayName: String? = nil) {
        self.handle = handle
        self.normalizedHandle = normalizedHandle
        self.displayName = displayName
    }
}
