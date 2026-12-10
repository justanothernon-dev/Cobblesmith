import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import SmithCore

/// One window bound at lookup time, so access checks and the capture that follows act on the same window.
public struct ScreenTarget: Sendable {
    public let info: ScreenWindowInfo
    public let capture: @Sendable (ScreenCaptureRenderOptions) async throws -> CGImage
    public let record: @Sendable (ScreenRecordOptions, URL) async throws -> ScreenRecordingMetrics
    public let startReplay: @Sendable (ScreenBufferStartOptions) async throws -> any ScreenReplayHandle

    package init(
        info: ScreenWindowInfo,
        capture: @escaping @Sendable (ScreenCaptureRenderOptions) async throws -> CGImage,
        record: @escaping @Sendable (ScreenRecordOptions, URL) async throws -> ScreenRecordingMetrics,
        startReplay: @escaping @Sendable (ScreenBufferStartOptions) async throws -> any ScreenReplayHandle
    ) {
        self.info = info
        self.capture = capture
        self.record = record
        self.startReplay = startReplay
    }
}

public protocol ScreenBackend: Sendable {
    func preflightAccess() -> Bool
    func listWindows(onScreenOnly: Bool) async throws -> [ScreenWindowInfo]
    /// Finds the window whether or not it is on screen.
    func target(windowId: UInt32) async throws -> ScreenTarget
}

/// Shared bounded ScreenCaptureKit window lookup used by both still and video capture.
enum ScreenNativeWindowLookup {
    static func content(onScreenOnly: Bool) async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw ScreenErrorTranslator.consentRequired }
        return try await bounded(seconds: 5, timeout: ScreenErrorTranslator.captureTimedOut) {
            // The host has no UI loop that initializes WindowServer for ScreenCaptureKit.
            await MainActor.run { _ = NSApplication.shared }
            try Task.checkCancellation()
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
        }
    }

    static func window(_ id: UInt32) async throws -> SCWindow {
        let content = try await content(onScreenOnly: false)
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return window
    }

    static func bounded<Value: Sendable>(
        seconds: Int, timeout: SmithError, _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            return try await AsyncTimeout.withTimeout(after: .seconds(seconds), timeoutError: timeout,
                                                      onCancel: {}, operation: operation)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ScreenErrorTranslator.translate(error)
        }
    }

    static func info(_ window: SCWindow) -> ScreenWindowInfo {
        let app = window.owningApplication
        return ScreenWindowInfo(windowId: window.windowID, appName: app?.applicationName ?? "",
                                bundleId: app?.bundleIdentifier, pid: app?.processID ?? 0, title: window.title,
                                frame: ScreenRect(window.frame), onScreen: window.isOnScreen,
                                windowLayer: window.windowLayer, active: window.isActive)
    }
}

public struct LiveScreenBackend: ScreenBackend {
    public init() {}

    public func preflightAccess() -> Bool { CGPreflightScreenCaptureAccess() }

    public func listWindows(onScreenOnly: Bool) async throws -> [ScreenWindowInfo] {
        try await ScreenNativeWindowLookup.content(onScreenOnly: onScreenOnly).windows
            .map(ScreenNativeWindowLookup.info)
    }

    public func target(windowId: UInt32) async throws -> ScreenTarget {
        let window = try await ScreenNativeWindowLookup.window(windowId)
        return ScreenTarget(
            info: ScreenNativeWindowLookup.info(window),
            capture: { try await Self.screenshot(window, options: $0) },
            record: { try await LiveScreenVideoBackend.recordWindow(nativeWindow: window, options: $0, tempURL: $1) },
            startReplay: { try await LiveScreenVideoBackend.startReplaySession(nativeWindow: window, options: $0) }
        )
    }

    private static func screenshot(_ window: SCWindow, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        try await ScreenNativeWindowLookup.bounded(seconds: 10, timeout: ScreenErrorTranslator.captureTimedOut) {
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCScreenshotConfiguration()
            configuration.dynamicRange = .sdr
            configuration.showsCursor = options.showCursor
            configuration.ignoreShadows = !options.includeShadows
            configuration.includeChildWindows = options.includeChildWindows
            var sourceSize: CGSize?
            if let crop = options.crop {
                try ScreenOptionValidation.validateCrop(crop)
                configuration.sourceRect = crop.cgRect
                sourceSize = crop.cgRect.size
            } else if !options.includeChildWindows {
                sourceSize = window.frame.size
            }
            // Child windows can extend past the frame, so their size stays native and is capped afterwards.
            if let sourceSize {
                let size = ScreenCaptureGeometry.outputSize(
                    sourceSize: sourceSize, pixelScale: Double(filter.pointPixelScale),
                    maxDimension: options.maxDimension, evenAlign: false
                )
                configuration.width = size.width
                configuration.height = size.height
            }
            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter,
                                                                        configuration: configuration)
            guard let image = output.sdrImage else { throw ScreenErrorTranslator.captureFailed }
            return image
        }
    }
}

private extension ScreenRect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
