import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import SmithCore

public protocol ScreenCaptureBackend: Sendable {
    func preflightAccess() -> Bool
    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot
    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage
}

/// Keeps the native window selected for access checks bound to the subsequent screenshot.
struct ScreenCaptureTarget: Sendable {
    let info: ScreenWindowInfo
    let capture: @Sendable (ScreenCaptureRenderOptions) async throws -> CGImage
}

extension ScreenCaptureBackend {
    func target(_ id: UInt32) async throws -> ScreenCaptureTarget {
        if let live = self as? LiveScreenCaptureBackend { return try await live.nativeTarget(id) }
        let snapshot = try await shareableContent(onScreenOnly: true)
        guard let info = snapshot.windows.first(where: { $0.windowId == id && $0.onScreen }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return ScreenCaptureTarget(info: info) { try await captureWindow(windowId: id, options: $0) }
    }
}

/// Shared bounded ScreenCaptureKit window lookup used by both still and video backends.
enum ScreenNativeWindowLookup {
    static func content(onScreenOnly: Bool) async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw ScreenErrorTranslator.consentRequired }
        return try await bounded(seconds: 5, timeout: ScreenErrorTranslator.consentRequired) {
            // The host has no UI loop that initializes WindowServer for ScreenCaptureKit.
            await MainActor.run { _ = NSApplication.shared }
            try Task.checkCancellation()
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
        }
    }

    static func window(_ id: UInt32) async throws -> (window: SCWindow, info: ScreenWindowInfo) {
        let content = try await content(onScreenOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id && $0.isOnScreen }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return (window, info(window, displays: content.displays))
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

    static func info(_ window: SCWindow, displays: [SCDisplay]) -> ScreenWindowInfo {
        // A window straddling displays belongs to the display containing its largest visible area.
        var bestId = kCGNullDirectDisplay
        var bestArea = 0.0
        for display in displays {
            let rect = window.frame.intersection(display.frame)
            guard !rect.isNull else { continue }
            let area = rect.width * rect.height
            if area > bestArea {
                bestArea = area
                bestId = display.displayID
            }
        }
        let app = window.owningApplication
        return ScreenWindowInfo(windowId: window.windowID, appName: app?.applicationName ?? "",
                                bundleId: app?.bundleIdentifier, pid: app?.processID ?? 0, title: window.title,
                                frame: ScreenRect(window.frame), onScreen: window.isOnScreen,
                                displayId: bestId, windowLayer: window.windowLayer, active: window.isActive)
    }
}

public struct LiveScreenCaptureBackend: ScreenCaptureBackend {
    public init() {}

    public func preflightAccess() -> Bool { CGPreflightScreenCaptureAccess() }

    public func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        let content = try await ScreenNativeWindowLookup.content(onScreenOnly: onScreenOnly)
        return ScreenShareableSnapshot(
            windows: content.windows.map { ScreenNativeWindowLookup.info($0, displays: content.displays) },
            displays: content.displays.map { ScreenDisplayInfo(displayId: $0.displayID, frame: ScreenRect($0.frame)) }
        )
    }

    func nativeWindow(_ id: UInt32) async throws -> (window: SCWindow, info: ScreenWindowInfo) {
        try await ScreenNativeWindowLookup.window(id)
    }

    fileprivate func nativeTarget(_ id: UInt32) async throws -> ScreenCaptureTarget {
        let resolved = try await ScreenNativeWindowLookup.window(id)
        let window = resolved.window
        return ScreenCaptureTarget(info: resolved.info) { options in
            try await ScreenNativeWindowLookup.bounded(seconds: 10, timeout: ScreenErrorTranslator.consentRequired) {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let configuration = SCScreenshotConfiguration()
                configuration.dynamicRange = .sdr
                configuration.showsCursor = options.showCursor
                configuration.ignoreShadows = !options.includeShadows
                configuration.includeChildWindows = options.includeChildWindows
                if let crop = options.crop {
                    try ScreenOptionValidation.validateCrop(crop)
                    configuration.sourceRect = crop.cgRect
                    // Preserve the crop's aspect ratio on both standard and Retina displays.
                    let capScale = Double(options.maxDimension) / max(crop.width, crop.height)
                    let scale = min(max(Double(filter.pointPixelScale), 1), capScale)
                    configuration.width = max(1, Int((crop.width * scale).rounded()))
                    configuration.height = max(1, Int((crop.height * scale).rounded()))
                }
                let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter,
                                                                            configuration: configuration)
                guard let image = output.sdrImage else { throw ScreenErrorTranslator.captureFailed }
                return image
            }
        }
    }

    public func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        try await nativeTarget(windowId).capture(options)
    }
}

private extension ScreenRect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
