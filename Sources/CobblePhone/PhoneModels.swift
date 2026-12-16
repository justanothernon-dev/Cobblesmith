import Foundation
import SmithCore

/// Line-1 outcome extras for `cobble phone calls` and `cobble phone voicemail`.
public struct PhoneOutcomeExtras: SmithDomainOutcomeExtras, Codable, Sendable, Equatable {
    public let storeModifiedAt: Date?
    public let stoppedEarly: Bool?

    public init(storeModifiedAt: Date? = nil, stoppedEarly: Bool? = nil) {
        self.storeModifiedAt = storeModifiedAt
        self.stoppedEarly = stoppedEarly == true ? true : nil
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
        guard rawTimestamp.isFinite else { return "" }
        let json = #"{"v":1,"ts":\#(rawTimestamp),"pk":\#(rowPK)}"#
        return Self.base64URL(Data(json.utf8))
    }

    public static func decode(_ raw: String) throws -> PhoneCursor {
        let base64 = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padding = String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: base64 + padding), base64URL(data) == raw,
              let payload = try? JSONDecoder().decode(PhoneCursorPayload.self, from: data),
              payload.version == 1, payload.timestamp.isFinite else {
            throw PhoneErrors.usageError("Invalid --cursor value.", hint: "Pass nextCursor from the previous page.")
        }
        return PhoneCursor(rawTimestamp: payload.timestamp, rowPK: payload.rowPK)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString(options: [.base64URLAlphabet, .omitPaddingCharacter])
    }
}

private struct PhoneCursorPayload: Decodable {
    let version: Int
    let timestamp: Double
    let rowPK: Int64

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case timestamp = "ts"
        case rowPK = "pk"
    }
}

/// Shared duration formatting for Call History and Voicemail payloads.
public enum PhoneDuration {
    /// Rounds a duration in seconds to 1 decimal place (clamped at 0 for negative or non-finite inputs).
    public static func roundedSeconds(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 0 }
        return (raw * 10).rounded() / 10
    }
}

/// Remote participant normalized Handle and passively hydrated Contact Card display name.
public struct PhoneParticipant: Codable, Sendable, Equatable {
    public let handle: String
    public let displayName: String?

    public init(handle: String, displayName: String? = nil) {
        self.handle = handle
        self.displayName = displayName
    }
}
