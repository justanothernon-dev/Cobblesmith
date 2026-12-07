import CoreGraphics
import SmithCore

public protocol ScreenCaptureBackend: Sendable {
    func preflightAccess() -> Bool
    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot
    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage
}

public struct LiveScreenCaptureBackend: ScreenCaptureBackend {
    public init() {}

    public func preflightAccess() -> Bool { false }

    public func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        throw ScreenErrorTranslator.unimplemented
    }

    public func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        throw ScreenErrorTranslator.unimplemented
    }
}
