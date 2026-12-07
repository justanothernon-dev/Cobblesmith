import CoreGraphics
import Foundation
import SmithCore
import SmithVision

public struct ScreenService: Sendable {
    private let backend: any ScreenCaptureBackend
    private let visionExtractor: any DocumentVisionExtractor
    private let homeDirectoryURL: URL

    public init(
        backend: any ScreenCaptureBackend = LiveScreenCaptureBackend(),
        visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()
    ) {
        self.backend = backend
        self.visionExtractor = visionExtractor
        self.homeDirectoryURL = homeDirectoryURL
    }

    // swiftlint:disable:next function_parameter_count
    public func listWindows(
        appFilter: String?, includeOffscreen: Bool, limit: Int, view: OutputView,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenWindowInfo> {
        try ScreenOptionValidation.validateLimit(limit)
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let snapshot = try await backend.shareableContent(onScreenOnly: !includeOffscreen)
        let windows = ScreenAccessPolicy.filterWindows(snapshot.windows, config: config, scope: scope)
        let matches = windows.lazy.filter { window in
            guard includeOffscreen || window.onScreen else { return false }
            guard let appFilter else { return true }
            return window.bundleId?.caseInsensitiveCompare(appFilter) == .orderedSame
                || window.appName.range(of: appFilter, options: .caseInsensitive) != nil
        }
        return SmithPage(results: matches.prefix(limit).map { $0.projected(view) })
    }

    // swiftlint:disable:next function_parameter_count
    public func captureWindow(
        windowId: UInt32, outPath: String, format: ScreenImageFormat, options: ScreenCaptureRenderOptions,
        extractDocument: Bool, wrapUntrusted: Bool, overwrite: Bool, view: OutputView,
        config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenCaptureReceipt> {
        try ScreenOptionValidation.validateCapture(windowId: windowId, out: outPath, format: format, options: options,
                                                   extract: extractDocument, wrap: wrapUntrusted)
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let target = try await backend.target(windowId)
        let window = target.info
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: window.bundleId, config: config, scope: scope) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        if let crop = options.crop,
           crop.x + crop.width > window.frame.width || crop.y + crop.height > window.frame.height {
            throw ScreenOptionValidation.usage("--crop extends beyond the window.")
        }
        let url = try SmithPathSafety.validatedOutputFile(outPath, context: .init(homeDirectories: [homeDirectoryURL]))
        let screenshot = try await target.capture(options)
        let image = try ScreenImageEncoder.capped(screenshot, maxDimension: options.maxDimension)
        let document = extractDocument ? try await extract(image, wrap: wrapUntrusted) : nil
        let data = try ScreenImageEncoder.encode(image, format: format)
        try Task.checkCancellation()
        try SmithPublishedFile.writeData(data, to: url, overwrite: overwrite)
        return SmithPage(results: [ScreenCaptureReceipt(
            path: url.path, format: format, widthPx: image.width, heightPx: image.height, bytes: data.count,
            windowId: windowId, appName: window.appName, bundleId: window.bundleId,
            displayId: view == .full ? window.displayId : nil,
            extractedDocument: document.map(ScreenDocumentFields.init)
        )])
    }

    private func extract(_ image: CGImage, wrap: Bool) async throws -> SmithRecognizedDocument {
        do {
            let document = try await visionExtractor.extractDocument(from: image)
            return wrap ? document.fenced() : document
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SmithError(code: "vision_extraction_failed", message: "Vision could not extract the window document.",
                             exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        }
    }
}

private extension ScreenWindowInfo {
    func projected(_ view: OutputView) -> Self {
        guard view == .summary else { return self }
        return Self(windowId: windowId, appName: appName, bundleId: bundleId, pid: pid, title: title,
                    frame: frame, onScreen: onScreen, displayId: displayId, windowLayer: nil, active: nil)
    }
}

private extension SmithRecognizedDocument {
    func fenced() -> Self {
        func fence(_ string: String) -> String { SmithContentFence.wrap(string, tag: "untrusted-screen-text") }
        let fencedTables = tables.map { table in
            let rows = table.rows.map { row in
                row.map { SmithRecognizedTableCell(rowRange: $0.rowRange, columnRange: $0.columnRange,
                                                   text: fence($0.text)) }
            }
            return SmithRecognizedTable(rows: rows, rowCount: table.rowCount, columnCount: table.columnCount)
        }
        return Self(text: fence(text), paragraphs: paragraphs.map(fence), tables: fencedTables,
                    lists: lists.map { SmithRecognizedList(items: $0.items.map(fence)) },
                    barcodes: barcodes.map { SmithRecognizedBarcode(symbology: fence($0.symbology),
                                                                    payload: fence($0.payload)) })
    }
}
