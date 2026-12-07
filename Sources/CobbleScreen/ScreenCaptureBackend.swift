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

public struct LiveScreenCaptureBackend: ScreenCaptureBackend {
    public init() {}

    public func preflightAccess() -> Bool { CGPreflightScreenCaptureAccess() }

    private func content(onScreenOnly: Bool) async throws -> SCShareableContent {
        guard preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        return try await bounded(seconds: 5) {
            // The host has no UI loop that initializes WindowServer for ScreenCaptureKit.
            await MainActor.run { _ = NSApplication.shared }
            try Task.checkCancellation()
            return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: onScreenOnly)
        }
    }

    public func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        let content = try await content(onScreenOnly: onScreenOnly)
        return ScreenShareableSnapshot(
            windows: content.windows.map { Self.info($0, displays: content.displays) },
            displays: content.displays.map { ScreenDisplayInfo(displayId: $0.displayID, frame: ScreenRect($0.frame)) }
        )
    }

    fileprivate func nativeTarget(_ id: UInt32) async throws -> ScreenCaptureTarget {
        let content = try await content(onScreenOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id && $0.isOnScreen }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return ScreenCaptureTarget(info: Self.info(window, displays: content.displays)) { options in
            try await bounded(seconds: 10) {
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
                    let scale = min(Double(filter.pointPixelScale), capScale)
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

    private static func info(_ window: SCWindow, displays: [SCDisplay]) -> ScreenWindowInfo {
        // A window straddling displays belongs to the display containing its largest visible area.
        let intersections = displays.map { display in
            let rect = window.frame.intersection(display.frame)
            return (id: display.displayID, area: rect.isNull ? 0 : rect.width * rect.height)
        }
        let display = intersections.filter { $0.area > 0 }.max { $0.area < $1.area }
        let app = window.owningApplication
        return ScreenWindowInfo(windowId: window.windowID, appName: app?.applicationName ?? "",
                                bundleId: app?.bundleIdentifier, pid: app?.processID ?? 0, title: window.title,
                                frame: ScreenRect(window.frame), onScreen: window.isOnScreen,
                                displayId: display?.id ?? kCGNullDirectDisplay,
                                windowLayer: window.windowLayer, active: window.isActive)
    }

    private func bounded<Value: Sendable>(
        seconds: Int, _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        do {
            // Neither one-shot API starts a persistent stream. AsyncTimeout discards late results.
            return try await AsyncTimeout.withTimeout(after: .seconds(seconds),
                                                      timeoutError: ScreenErrorTranslator.consentRequired,
                                                      onCancel: {}, operation: operation)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ScreenErrorTranslator.translate(error)
        }
    }
}

private extension ScreenRect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}
