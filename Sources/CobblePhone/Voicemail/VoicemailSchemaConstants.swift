import Foundation

/// Schema constants verified against live macOS 27 `FaceTimeMessageStore-local.sqlitedb` (Pre-Slice-3 gate).
///
/// Observed `(ZMAILBOXTYPE, ZMAILBOXTYPEV2)` tuples: `(0, -1)`, `(0, 0)`, `(1, -1)`, and `(2, -1)`.
/// `ZMAILBOXTYPEV2` holds the unmigrated sentinel `-1` on almost all rows, so the effective bucket prefers a
/// non-negative V2 value and otherwise falls back to `ZMAILBOXTYPE` (a bare `COALESCE` would keep `-1`).
/// `ZTRANSCRIPT` holds every `NSKeyedArchiver` transcript; `ZTRANSCRIPTDATA` holds Protobuf or empty bytes and
/// is used only when `ZTRANSCRIPT` is null or empty and the bytes begin with a property-list header.
/// `ZRECORDUUID` is a 16-byte BLOB, and purged CloudKit tombstones carry a non-null `ZDATEDELETED`.
public enum VoicemailSchemaConstants {
    public static let staleThresholdSeconds: TimeInterval = 86_400
    public static let defaultLimit = 25
    public static let maxLimit = 200
    public static let maxSegments = 2_000
    public static let searchRowScanBudget = 500
    public static let searchTranscriptDecodeBudget = 200
    public static let searchSnippetMaxCharacters = 300
    public static let transcriptSource = "apple_voicemail"
    public static let untrustedFenceTag = "untrusted-voicemail-transcript"

    public static let messageTable = "ZSTOREDMESSAGE"
    public static let recordUUIDByteCount = 16

    /// Columns every supported `ZSTOREDMESSAGE` carries; a missing one is `voicemail_schema_unsupported`.
    public static let requiredColumns: [String] = [
        "Z_PK", "ZRECORDUUID", "ZFROM", "ZDATECREATED", "ZDATEDELETED", "ZDURATION", "ZISREAD", "ZFILETYPE"
    ]
    /// At least one transcript column must exist.
    public static let transcriptColumns: [String] = ["ZTRANSCRIPT", "ZTRANSCRIPTDATA"]
    /// Columns that degrade to `nil` when absent.
    public static let optionalColumns: [String] = [
        "ZDATEMODIFIED", "ZCALLUUID", "ZRECIPIENT", "ZTRANSCRIPTIONSTATUS", "ZTRANSCRIPTTYPE"
    ]
    public static let mailboxColumn = "ZMAILBOXTYPE"
    public static let mailboxV2Column = "ZMAILBOXTYPEV2"

    public static let carrierProvider = "com.apple.coretelephony"
    public static let faceTimeProvider = "com.apple.telephonyutilities.callservicesd.FaceTimeProvider"
    public static let faceTimeProviders: [String] = [faceTimeProvider, "com.apple.FaceTime"]
    /// Carrier `ZMESSAGETYPE` values (`0` with `MOV`, `1` with `amr`).
    public static let carrierMessageTypes: [Int] = [0, 1]
    public static let faceTimeAudioMessageType = 0
    public static let faceTimeAudioMessageTypes: [Int] = [0, 1]
    public static let faceTimeVideoMessageType = 2

    /// Property-list headers accepted for the `ZTRANSCRIPTDATA` fallback (`bplist00` and `<?xml`).
    public static let binaryPlistHeaderHex = "62706C6973743030"
    public static let xmlPlistHeaderHex = "3C3F786D6C"

    /// Any other or missing provider / message type maps to `.unknown` without guessing.
    public static func kind(provider: String?, messageType: Int?) -> VoicemailKind {
        guard let provider, let messageType else { return .unknown }
        if provider == carrierProvider {
            return carrierMessageTypes.contains(messageType) ? .carrier : .unknown
        }
        if faceTimeProviders.contains(provider) {
            if faceTimeAudioMessageTypes.contains(messageType) { return .facetimeAudio }
            return messageType == faceTimeVideoMessageType ? .facetimeVideo : .unknown
        }
        return .unknown
    }

    /// `0 -> .inbox`, `1 -> .blocked`, `2 -> .deleted`; a missing or unrecognized bucket is `.unknown`.
    public static func mailbox(forBucket bucket: Int?) -> VoicemailMailbox {
        switch bucket {
        case 0: .inbox
        case 1: .blocked
        case 2: .deleted
        default: .unknown
        }
    }

    public static func bucket(for filter: VoicemailMailboxFilter) -> Int? {
        switch filter {
        case .inbox: 0
        case .blocked: 1
        case .deleted: 2
        case .all: nil
        }
    }

    public static func mimeType(forFileType fileType: String?) -> String? {
        switch fileType?.lowercased() {
        case "amr": "audio/amr"
        case "m4a": "audio/mp4"
        case "mov": "video/quicktime"
        default: nil
        }
    }
}
