import CoreGraphics
import Foundation
import SmithCore
import SmithVision

public struct ScreenService: Sendable {
    public static let maxMultiCaptureWindows = 20

    let backend: any ScreenBackend
    private let visionExtractor: any DocumentVisionExtractor
    let homeDirectoryURL: URL
    let temporaryDirectoryURL: URL

    public init(
        backend: any ScreenBackend = LiveScreenBackend(),
        visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory
    ) {
        self.backend = backend
        self.visionExtractor = visionExtractor
        self.homeDirectoryURL = homeDirectoryURL
        self.temporaryDirectoryURL = temporaryDirectoryURL
    }

    public func listWindows(
        appFilter: String?, onScreenOnly: Bool, limit: Int, config: CobbleScreenConfig
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenWindowInfo> {
        try ScreenOptionValidation.validateLimit(limit)
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let listed = try await backend.listWindows(onScreenOnly: onScreenOnly)
        let windows = ScreenAccessPolicy.filterWindows(listed, config: config)
        let matches = windows.lazy.filter { window in
            guard !onScreenOnly || window.onScreen else { return false }
            guard let appFilter else { return true }
            return window.bundleId?.caseInsensitiveCompare(appFilter) == .orderedSame
                || window.appName.range(of: appFilter, options: .caseInsensitive) != nil
        }
        return SmithPage(results: Array(matches.prefix(limit)))
    }

    public func captureWindows(
        target: ScreenTargetQuery, outPath: String?, format: ScreenImageFormat, options: ScreenCaptureRenderOptions,
        extractDocument: Bool = true, wrapUntrusted: Bool = false, overwrite: Bool = false,
        config: CobbleScreenConfig
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenCaptureReceipt> {
        try ScreenOptionValidation.validateCapture(target: target, out: outPath, format: format, options: options,
                                                   extract: extractDocument, wrap: wrapUntrusted)
        switch target {
        case .windowId(let windowId):
            let resolved = try await ScreenAccessPolicy.permittedTarget(
                windowId: windowId, backend: backend, config: config
            )
            let destination = try resolveCaptureDestination(outPath: outPath, targetCount: 1, totalMatches: 1)
            let url = try prevalidatedOutputURL(for: resolved.info, destination: destination,
                                                format: format, crop: options.crop)
            let receipt = try await captureOne(
                target: resolved, url: url, format: format, options: options,
                extractDocument: extractDocument, wrapUntrusted: wrapUntrusted, overwrite: overwrite
            )
            return SmithPage(results: [receipt])
        case .app(let app, let title):
            let (windows, totalMatches) = try await ScreenAccessPolicy.matchedCaptureWindows(
                app: app, title: title, maxTargets: Self.maxMultiCaptureWindows, backend: backend, config: config
            )
            let destination = try resolveCaptureDestination(
                outPath: outPath, targetCount: windows.count, totalMatches: totalMatches
            )
            // Pre-validate crop bounds and output destinations across ALL matched windows before writing any file.
            let planned = try windows.map { window in
                (window: window, url: try prevalidatedOutputURL(for: window, destination: destination,
                                                                format: format, crop: options.crop))
            }
            let warnings = totalMatches > Self.maxMultiCaptureWindows
                ? ["Captured first \(Self.maxMultiCaptureWindows) of \(totalMatches) matching windows; "
                    + "narrow with --title or a window ID."]
                : []
            if planned.count == 1, let only = planned.first {
                let resolved = try await ScreenAccessPolicy.permittedTarget(
                    windowId: only.window.windowId, backend: backend, config: config
                )
                let receipt = try await captureOne(
                    target: resolved, url: only.url, format: format, options: options,
                    extractDocument: extractDocument, wrapUntrusted: wrapUntrusted, overwrite: overwrite
                )
                return SmithPage(outcome: SmithOutcome(warnings: warnings), results: [receipt])
            }
            return try await captureBatch(
                planned: planned, format: format, options: options, extractDocument: extractDocument,
                wrapUntrusted: wrapUntrusted, overwrite: overwrite, warnings: warnings, config: config
            )
        }
    }

    private enum CaptureDestination {
        case file(URL)
        case directory(URL)
    }

    private func resolveCaptureDestination(
        outPath: String?, targetCount: Int, totalMatches: Int
    ) throws -> CaptureDestination {
        guard let outPath else {
            let directory = try ScreenOutputPaths.defaultDirectory(
                temporaryDirectoryURL: temporaryDirectoryURL, homeDirectoryURL: homeDirectoryURL
            )
            return .directory(directory)
        }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: outPath, isDirectory: &isDirectory), isDirectory.boolValue {
            let directory = try SmithPathSafety.validatedOutputDirectory(
                outPath, context: .init(homeDirectories: [homeDirectoryURL])
            )
            return .directory(directory)
        }
        if outPath.hasSuffix("/") {
            throw ScreenOptionValidation.usage("--out directory does not exist.")
        }
        if targetCount > 1 {
            throw ScreenOptionValidation.usage(
                "Matched \(totalMatches) windows; omit --out, pass an existing directory, "
                    + "or narrow with --title or a window ID."
            )
        }
        let file = try SmithPathSafety.validatedOutputFile(outPath, context: .init(homeDirectories: [homeDirectoryURL]))
        return .file(file)
    }

    private func prevalidatedOutputURL(
        for window: ScreenWindowInfo, destination: CaptureDestination, format: ScreenImageFormat, crop: ScreenRect?
    ) throws -> URL {
        if let crop, crop.x + crop.width > window.frame.width || crop.y + crop.height > window.frame.height {
            throw ScreenOptionValidation.usage("--crop extends beyond the window.")
        }
        switch destination {
        case .file(let fileURL):
            return fileURL
        case .directory(let directoryURL):
            let filename = ScreenOutputPaths.windowFilename(
                appName: window.appName, windowId: window.windowId, extension: format.fileExtension
            )
            return try SmithPathSafety.validatedOutputFile(
                directoryURL.appendingPathComponent(filename).path,
                context: .init(homeDirectories: [homeDirectoryURL])
            )
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func captureBatch(
        planned: [(window: ScreenWindowInfo, url: URL)], format: ScreenImageFormat,
        options: ScreenCaptureRenderOptions, extractDocument: Bool, wrapUntrusted: Bool,
        overwrite: Bool, warnings: [String], config: CobbleScreenConfig
    ) async throws -> SmithPage<EmptyOutcomeExtras, ScreenCaptureReceipt> {
        var receipts: [ScreenCaptureReceipt] = []
        receipts.reserveCapacity(planned.count)
        var hasFailure = false
        for item in planned {
            do {
                let resolved = try await ScreenAccessPolicy.permittedTarget(
                    windowId: item.window.windowId, backend: backend, config: config
                )
                let receipt = try await captureOne(
                    target: resolved, url: item.url, format: format, options: options,
                    extractDocument: extractDocument, wrapUntrusted: wrapUntrusted, overwrite: overwrite
                )
                receipts.append(receipt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let translated = ScreenErrorTranslator.translate(error)
                receipts.append(ScreenCaptureReceipt(failedWindow: item.window, error: translated.payload))
                hasFailure = true
            }
        }
        return SmithPage(
            outcome: SmithOutcome(warnings: warnings), results: receipts, hasBatchPartialFailure: hasFailure
        )
    }

    // swiftlint:disable:next function_parameter_count
    private func captureOne(
        target: ScreenTarget, url: URL, format: ScreenImageFormat,
        options: ScreenCaptureRenderOptions, extractDocument: Bool, wrapUntrusted: Bool, overwrite: Bool
    ) async throws -> ScreenCaptureReceipt {
        let window = target.info
        let screenshot = try await target.capture(options)
        let image = try ScreenImageEncoder.capped(screenshot, maxDimension: options.maxDimension)
        let document = extractDocument ? try await extract(image, wrap: wrapUntrusted) : nil
        let data = try ScreenImageEncoder.encode(image, format: format)
        try Task.checkCancellation()
        try SmithPublishedFile.writeData(data, to: url, overwrite: overwrite)
        return ScreenCaptureReceipt(
            path: url.path, format: format, dimensions: "\(image.width)x\(image.height)", bytes: data.count,
            windowId: window.windowId, appName: window.appName, bundleId: window.bundleId,
            extractedDocument: document.map(ScreenDocumentFields.init)
        )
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
