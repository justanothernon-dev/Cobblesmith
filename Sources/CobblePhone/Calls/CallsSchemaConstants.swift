import Foundation

/// Schema and bitmask constants verified against live macOS 27 `CallHistory.storedata` (Pre-Slice-2 gate).
public enum CallsSchemaConstants {
    public static let staleThresholdSeconds: TimeInterval = 86_400
    public static let defaultLimit = 25
    public static let maxLimit = 200
}
