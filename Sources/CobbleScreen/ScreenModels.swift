import Foundation
import SmithVision

public struct ScreenRect: Codable, Sendable, Equatable {
    // Public frame coordinates use the documented x and y keys.
    // swiftlint:disable:next identifier_name
    public let x: Double
    // swiftlint:disable:next identifier_name
    public let y: Double
    public let width: Double
    public let height: Double
}

public struct ScreenDisplayInfo: Sendable, Equatable {
    public let displayId: UInt32
    public let frame: ScreenRect
}

public struct ScreenWindowInfo: Codable, Sendable, Equatable {
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let pid: Int32
    public let title: String?
    public let frame: ScreenRect
    public let onScreen: Bool
    public let displayId: UInt32
    // Full view only (nil in summary):
    public let windowLayer: Int?
    public let active: Bool?
}

public struct ScreenShareableSnapshot: Sendable, Equatable {
    public let windows: [ScreenWindowInfo]
    public let displays: [ScreenDisplayInfo]
}

public enum ScreenImageFormat: String, Codable, Sendable, Equatable, CaseIterable {
    case jpeg, png
}

public struct ScreenCaptureRenderOptions: Sendable, Equatable {
    public let maxDimension: Int                    // 256...4096, default 2048
    public let crop: ScreenRect?
    public let showCursor: Bool
    public let includeShadows: Bool
    public let includeChildWindows: Bool
}

public struct ScreenCaptureReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: ScreenImageFormat
    public let widthPx: Int
    public let heightPx: Int
    public let bytes: Int
    public let windowId: UInt32
    public let appName: String
    public let bundleId: String?
    public let displayId: UInt32?                   // full view only
    public let document: SmithRecognizedDocument?   // emitted when --extract-document
}
