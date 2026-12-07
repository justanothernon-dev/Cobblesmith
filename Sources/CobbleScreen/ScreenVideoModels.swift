import Foundation

public enum ScreenVideoFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case mp4, mov
}

public struct ScreenRecordOptions: Sendable, Equatable {
    public let durationSeconds: Double              // 1...30
    public let format: ScreenVideoFormat
    public let fps: Int                             // 1...60, default 30
    public let maxDimension: Int                    // 256...3840, default 1920
    public let audio: Bool                          // owner-only; mic always false
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenBufferStartOptions: Sendable, Equatable {
    public let fps: Int
    public let maxDimension: Int
    public let audio: Bool
    public let lifetimeSeconds: Int                 // 15...1800, default 300
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenRecordingMetrics: Sendable, Equatable {
    public let durationSeconds: Double
    public let bytes: Int
}

public struct ScreenRecordingReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: ScreenVideoFormat
    public let durationSeconds: Double
    public let bytes: Int
    public let audio: Bool?                         // omitted when false
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let sessionId: String?                   // buffer export only
}

public struct ScreenBufferStatus: Codable, Sendable, Equatable {
    public let sessionId: String?
    public let windowId: UInt32?
    public let appName: String?
    public let bundleId: String?
    public let audio: Bool?
    public let maxClipSeconds: Int?                 // 15 when active
    public let startedAt: Date?
    public let expiresAt: Date?
    public let lastTerminationReason: String?       // "expired" | "window_closed" | "system_stopped"
}

public struct ScreenBufferStopReceipt: Codable, Sendable, Equatable {
    public let stopped: Bool
    public let wasRunning: Bool
}
