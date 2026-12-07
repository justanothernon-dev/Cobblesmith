import Foundation
import SmithCore
import SmithVision

public struct ScreenService: Sendable {
    public init(
        backend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
        visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()
    ) {}

    // Preserve the approved public service signatures.
    // swiftlint:disable:next function_parameter_count
    public func listWindows(
        appFilter: String?, includeOffscreen: Bool, limit: Int, view: OutputView,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenWindowInfo> {
        throw ScreenErrorTranslator.unimplemented
    }

    // swiftlint:disable:next function_parameter_count
    public func captureWindow(
        windowId: UInt32, outPath: String, format: ScreenImageFormat, options: ScreenCaptureRenderOptions,
        extractDocument: Bool, wrapUntrusted: Bool, overwrite: Bool, view: OutputView,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenCaptureReceipt> {
        throw ScreenErrorTranslator.unimplemented
    }
}
