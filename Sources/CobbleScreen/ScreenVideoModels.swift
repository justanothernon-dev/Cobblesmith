import Foundation
import SmithCore
import UniformTypeIdentifiers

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

    package init(durationSeconds: Double, format: ScreenVideoFormat, fps: Int, maxDimension: Int, audio: Bool,
                 showCursor: Bool, includeShadows: Bool, includeChildWindows: Bool) {
        self.durationSeconds = durationSeconds
        self.format = format
        self.fps = fps
        self.maxDimension = maxDimension
        self.audio = audio
        self.showCursor = showCursor
        self.includeShadows = includeShadows
        self.includeChildWindows = includeChildWindows
    }
}

public struct ScreenBufferStartOptions: Sendable, Equatable {
    public let fps: Int
    public let maxDimension: Int
    public let audio: Bool
    public let lifetimeSeconds: Int                 // 15...1800, default 300
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool

    package init(fps: Int, maxDimension: Int, audio: Bool, lifetimeSeconds: Int, showCursor: Bool,
                 includeShadows: Bool, includeChildWindows: Bool) {
        self.fps = fps
        self.maxDimension = maxDimension
        self.audio = audio
        self.lifetimeSeconds = lifetimeSeconds
        self.showCursor = showCursor
        self.includeShadows = includeShadows
        self.includeChildWindows = includeChildWindows
    }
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

/// Why a Replay Buffer ended without `buffer stop`.
public enum ScreenReplayTermination: String, Sendable, Equatable {
    case expired
    case windowClosed = "window_closed"
    case systemStopped = "system_stopped"
}

package extension ScreenRecordOptions {
    func validate(windowId: UInt32, out: String) throws {
        guard (1...30).contains(durationSeconds) else {
            throw ScreenOptionValidation.usage("--duration must be 1...30 seconds.")
        }
        try ScreenVideoValidation.stream(windowId: windowId, fps: fps, maxDimension: maxDimension)
        try ScreenVideoValidation.output(out, format: format)
    }
}

package extension ScreenBufferStartOptions {
    func validate(windowId: UInt32) throws {
        guard (15...1800).contains(lifetimeSeconds) else {
            throw ScreenOptionValidation.usage("--lifetime-seconds must be 15...1800.")
        }
        try ScreenVideoValidation.stream(windowId: windowId, fps: fps, maxDimension: maxDimension)
    }
}

package enum ScreenVideoValidation {
    package static let maxClipSeconds = 15

    static func stream(windowId: UInt32, fps: Int, maxDimension: Int) throws {
        guard windowId > 0 else { throw ScreenOptionValidation.usage("Provide a positive window ID.") }
        guard (1...60).contains(fps) else { throw ScreenOptionValidation.usage("--fps must be 1...60.") }
        guard (256...3840).contains(maxDimension) else {
            throw ScreenOptionValidation.usage("--max-dimension must be 256...3840.")
        }
    }

    static func output(_ out: String, format: ScreenVideoFormat) throws {
        guard !out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !out.hasSuffix("/") else {
            throw ScreenOptionValidation.usage("--out requires a file path.")
        }
        let expected: UTType = format == .mov ? .quickTimeMovie : .mpeg4Movie
        let suffix = (out as NSString).pathExtension.lowercased()
        if !suffix.isEmpty, let type = UTType(filenameExtension: suffix), type.isDeclared, type != expected {
            throw ScreenOptionValidation.usage("--out must end in .\(format.rawValue) to match the video format.")
        }
    }

    package static func export(seconds: Double, out: String) throws {
        guard (1...Double(maxClipSeconds)).contains(seconds) else {
            throw ScreenOptionValidation.usage("--seconds must be 1...\(maxClipSeconds).")
        }
        try output(out, format: .mp4)
    }
}
