import Foundation

/// Schema and bitmask constants verified against live macOS 27 `CallHistory.storedata` (Pre-Slice-2 gate).
///
/// Observed `(ZCALLTYPE, ZSERVICE_PROVIDER, ZCALL_CATEGORY)` tuples on macOS 27:
/// `(1, "com.apple.Telephony", 1)` telephony audio, `(16, "com.apple.FaceTime", 1)` FaceTime Audio, and
/// `(8, "com.apple.FaceTime", 2)` FaceTime Video. `ZCALLDBPROPERTIES` holds only timer columns (no iCloud
/// sync timestamp), so freshness uses `max(mtime(db), mtime(wal))` against `staleThresholdSeconds`.
public enum CallsSchemaConstants {
    public static let staleThresholdSeconds: TimeInterval = 86_400
    public static let defaultLimit = 25
    public static let maxLimit = 200

    public static let callTable = "ZCALLRECORD"
    public static let handleTable = "ZHANDLE"
    public static let joinTableSuffix = "REMOTEPARTICIPANTHANDLES"
    public static let joinCallColumnSuffix = "REMOTEPARTICIPANTCALLS"
    public static let joinHandleColumnSuffix = "REMOTEPARTICIPANTHANDLES"

    /// Columns every supported `ZCALLRECORD` carries; a missing one is `calls_schema_unsupported`.
    public static let requiredColumns: [String] = [
        "Z_PK", "ZUNIQUE_ID", "ZDATE", "ZDURATION", "ZORIGINATED", "ZANSWERED", "ZADDRESS", "ZSERVICE_PROVIDER"
    ]

    /// Columns that degrade to `nil` when absent (or `unsupported_filter` when explicitly filtered).
    public static let optionalColumns: [String] = [
        "ZREAD", "ZHASMESSAGE", "ZCALLTYPE", "ZCALL_CATEGORY", "ZNAME", "ZISO_COUNTRY_CODE", "ZLOCATION",
        "ZORIGINATINGDEVICENAME", "ZJUNKCONFIDENCE", "ZFILTERED_OUT_REASON", "ZBLOCKEDBYEXTENSIONNAME",
        "ZBLOCKEDBYEXTENSION", "ZDISCONNECTED_CAUSE"
    ]

    public static let telephonyProvider = "com.apple.Telephony"
    public static let faceTimeProvider = "com.apple.FaceTime"

    /// Telephony (`1`) and FaceTime Audio (`2`, `16`) bitmasks.
    public static let audioCallTypes: [Int] = [1, 2, 16]
    /// FaceTime Video bitmask.
    public static let videoCallTypes: [Int] = [8]

    /// Decision Table A: unrecognized or missing `ZCALLTYPE` maps to `.unknown` without guessing.
    public static func media(forCallType callType: Int?) -> CallMediaKind {
        guard let callType else { return .unknown }
        if videoCallTypes.contains(callType) { return .video }
        if audioCallTypes.contains(callType) { return .audio }
        return .unknown
    }

    public static func service(forProvider provider: String?) -> CallServiceKind {
        switch provider {
        case telephonyProvider: .telephony
        case faceTimeProvider: .facetime
        default: .other
        }
    }

    /// Blocked or filtered calls (`ZFILTERED_OUT_REASON == 6`) stay `.missed`, matching Phone.app.
    public static func direction(originated: Int, answered: Int) -> CallDirection {
        if originated != 0 { return .outgoing }
        return answered != 0 ? .incoming : .missed
    }
}
