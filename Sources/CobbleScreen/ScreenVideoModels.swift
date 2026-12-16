import Foundation
import SmithCore
import UniformTypeIdentifiers

public enum ScreenVideoFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case mp4, mov
}

extension ScreenVideoFormat {
    var uniformType: UTType { self == .mov ? .quickTimeMovie : .mpeg4Movie }
}

public struct ScreenRecordOptions: Sendable, Equatable {
    public let durationSeconds: Double              // 1...30
    public let format: ScreenVideoFormat
    public let fps: Int                             // 1...60, default 30
    public let maxDimension: Int                    // 256...3840, default 1920
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool

    package init(durationSeconds: Double, format: ScreenVideoFormat, fps: Int, maxDimension: Int,
                 showCursor: Bool, includeShadows: Bool, includeChildWindows: Bool) {
        self.durationSeconds = durationSeconds
        self.format = format
        self.fps = fps
        self.maxDimension = maxDimension
        self.showCursor = showCursor
        self.includeShadows = includeShadows
        self.includeChildWindows = includeChildWindows
    }
}

public struct ScreenBufferStartOptions: Sendable, Equatable {
    public let fps: Int
    public let maxDimension: Int
    public let lifetimeSeconds: Int                 // 15...1800, default 300
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool

    package init(fps: Int, maxDimension: Int, lifetimeSeconds: Int, showCursor: Bool,
                 includeShadows: Bool, includeChildWindows: Bool) {
        self.fps = fps
        self.maxDimension = maxDimension
        self.lifetimeSeconds = lifetimeSeconds
        self.showCursor = showCursor
        self.includeShadows = includeShadows
        self.includeChildWindows = includeChildWindows
    }
}

public struct ScreenRecordingMetrics: Sendable, Equatable {
    public let durationSeconds: Double
}

public struct ScreenRecordingReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: ScreenVideoFormat
    public let durationSeconds: Double
    public let bytes: Int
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
    public let maxClipSeconds: Int?                 // 15 when active
    public let startedAt: Date?
    public let expiresAt: Date?
    public let lastTerminationReason: String?       // "expired" | "window_closed" | "system_stopped"
}

public struct ScreenBufferStopReceipt: Codable, Sendable, Equatable {
    public let stopped: Bool
    public let wasRunning: Bool
}

/// Why a Replay Buffer ended without `buffer stop`.
public enum ScreenReplayTermination: String, Sendable, Equatable {
    case expired
    case windowClosed = "window_closed"
    case systemStopped = "system_stopped"
}

package extension ScreenRecordOptions {
    func validate(target: ScreenTargetQuery, out: String?) throws {
        guard (1...30).contains(durationSeconds) else {
            throw ScreenOptionValidation.usage("--duration must be 1...30 seconds.")
        }
        try ScreenVideoValidation.stream(target: target, fps: fps, maxDimension: maxDimension)
        if let out {
            try ScreenOptionValidation.validateOutputPath(out, expectedType: format.uniformType,
                                                          formatName: format.rawValue)
        }
    }
}

package extension ScreenBufferStartOptions {
    func validate(target: ScreenTargetQuery) throws {
        guard (15...1800).contains(lifetimeSeconds) else {
            throw ScreenOptionValidation.usage("--lifetime-seconds must be 15...1800.")
        }
        try ScreenVideoValidation.stream(target: target, fps: fps, maxDimension: maxDimension)
    }
}

package enum ScreenVideoValidation {
    package static let maxClipSeconds = 15

    static func stream(target: ScreenTargetQuery, fps: Int, maxDimension: Int) throws {
        try ScreenOptionValidation.validateTarget(target)
        guard (1...60).contains(fps) else { throw ScreenOptionValidation.usage("--fps must be 1...60.") }
        guard (256...3840).contains(maxDimension) else {
            throw ScreenOptionValidation.usage("--max-dimension must be 256...3840.")
        }
    }

    package static func export(seconds: Double, out: String?) throws {
        guard (1...Double(maxClipSeconds)).contains(seconds) else {
            throw ScreenOptionValidation.usage("--seconds must be 1...\(maxClipSeconds).")
        }
        if let out {
            let format = ScreenVideoFormat.mp4
            try ScreenOptionValidation.validateOutputPath(out, expectedType: format.uniformType,
                                                          formatName: format.rawValue)
        }
    }
}
