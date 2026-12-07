import Foundation

/// Schema constants verified against live macOS 27 `FaceTimeMessageStore-local.sqlitedb` (Pre-Slice-3 gate).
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
}
