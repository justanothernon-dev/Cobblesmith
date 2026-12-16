@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import SmithVision
import Testing

@Suite("Screen Wave 2 filtering, pre-validation, partial failures, and caps")
struct ScreenWave2EdgeTests {
    @Test("Filters tiny, menubar-strip, and non-layer-0 helper windows while keeping real offscreen windows")
    func filtersHelperSurfacesFromListingsAndAppMatching() async throws {
        let windows = [
            // Invisible menubar strips at layer 0 (live macOS Finder shape)
            EdgeFixtureBackend.window(101, "Finder", "com.apple.finder", width: 1920, height: 30, onScreen: false),
            EdgeFixtureBackend.window(102, "Finder", "com.apple.finder", width: 1352, height: 29, onScreen: false),
            // Tiny helper surface at layer 0
            EdgeFixtureBackend.window(103, "Finder", "com.apple.finder", width: 40, height: 40, onScreen: true),
            // Non-normal window layer (status item / floating panel)
            EdgeFixtureBackend.window(104, "Finder", "com.apple.finder", width: 800, height: 600,
                                      onScreen: true, layer: 25),
            // Real offscreen Finder window
            EdgeFixtureBackend.window(105, "Finder", "com.apple.finder", title: "Documents",
                                      width: 920, height: 436, onScreen: false)
        ]
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let service = ScreenService(
            backend: EdgeFixtureBackend(windows: windows), visionExtractor: EdgeFixtureVision(),
            temporaryDirectoryURL: tempRoot
        )

        // Default `windows` listing only surfaces the real offscreen window.
        let listed = try await service.listWindows(
            appFilter: "Finder", onScreenOnly: false, limit: 50, config: .default
        )
        #expect(listed.results.map(\.windowId) == [105])

        // `--app Finder` resolves directly to the single real window without hitting helper strips.
        let render = defaultRender()
        let captured = try await service.captureWindows(
            target: .app("Finder", title: nil), outPath: nil, format: .jpeg, options: render, config: .default
        )
        #expect(captured.results.map(\.windowId) == [105])
        #expect(!captured.hasBatchPartialFailure)

        // Explicit WINDOW_ID targeting still works for any permitted window ID.
        let explicit = try await service.captureWindows(
            target: .windowId(104), outPath: nil, format: .jpeg, options: render, config: .default
        )
        #expect(explicit.results.map(\.windowId) == [104])
    }

    @Test("Multi-window capture pre-validates --crop across all matched windows before writing any file")
    func multiWindowPreValidatesCropBeforeWriting() async throws {
        let windows = [
            EdgeFixtureBackend.window(1, "Notes", "com.apple.Notes", width: 800, height: 600),
            EdgeFixtureBackend.window(2, "Notes", "com.apple.Notes", width: 200, height: 200)
        ]
        let outDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outDir) }
        let service = ScreenService(
            backend: EdgeFixtureBackend(windows: windows), visionExtractor: EdgeFixtureVision()
        )
        let crop = ScreenRect(x: 0, y: 0, width: 400, height: 400)
        let render = ScreenCaptureRenderOptions(
            maxDimension: 256, crop: crop, showCursor: false, includeShadows: false, includeChildWindows: false
        )
        let error = await #expect(throws: SmithError.self) {
            _ = try await service.captureWindows(
                target: .app("Notes", title: nil), outPath: outDir.path, format: .jpeg,
                options: render, config: .default
            )
        }
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode.rawValue == 2)
        // Zero files were written for window 1 before rejecting window 2's crop.
        #expect(try FileManager.default.contentsOfDirectory(atPath: outDir.path).isEmpty)
    }

    @Test("Multi-window runtime failure returns saved receipts plus inline error and exits 5 without orphaning files")
    func multiWindowPartialFailureReturnsReceiptsAndInlineErrors() async throws {
        let windows = [
            EdgeFixtureBackend.window(11, "Notes", "com.apple.Notes", width: 640, height: 360),
            EdgeFixtureBackend.window(12, "Notes", "com.apple.Notes", width: 640, height: 360)
        ]
        let outDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outDir) }
        let backend = EdgeFixtureBackend(windows: windows, failingCaptureIDs: [12])
        let service = ScreenService(backend: backend, visionExtractor: EdgeFixtureVision())

        let page = try await service.captureWindows(
            target: .app("Notes", title: nil), outPath: outDir.path, format: .jpeg,
            options: defaultRender(), config: .default
        )
        #expect(page.hasBatchPartialFailure == true)
        #expect(page.resolvedExitCode.rawValue == 5)
        #expect(page.results.count == 2)

        let first = try #require(page.results.first)
        let firstPath = try #require(first.path)
        #expect(first.windowId == 11)
        #expect(first.error == nil)
        #expect(FileManager.default.fileExists(atPath: firstPath))

        let second = try #require(page.results.last)
        #expect(second.windowId == 12)
        #expect(second.path == nil)
        #expect(second.error?.code == "capture_failed")
        #expect(second.error?.version == nil)
    }

    @Test("Multi-window capture caps at 20 windows and emits a warning")
    func multiWindowCapEmitsWarning() async throws {
        let windows = (1...22).map { index in
            EdgeFixtureBackend.window(UInt32(index), "Deck", "org.example.deck", width: 640, height: 360)
        }
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let service = ScreenService(
            backend: EdgeFixtureBackend(windows: windows), visionExtractor: EdgeFixtureVision(),
            temporaryDirectoryURL: tempRoot
        )
        let page = try await service.captureWindows(
            target: .app("Deck", title: nil), outPath: nil, format: .jpeg,
            options: defaultRender(), extractDocument: false, config: .default
        )
        #expect(page.results.count == 20)
        #expect(!page.hasBatchPartialFailure)
        #expect(page.outcome.warnings?.first?.contains("Captured first 20 of 22 matching windows") == true)
    }

    @Test("Capture rejects a nonexistent trailing-slash directory with exit 2")
    func nonexistentOutDirectoryExits2() async throws {
        let windows = [EdgeFixtureBackend.window(17, "Safari", "com.apple.Safari", width: 640, height: 360)]
        let service = ScreenService(
            backend: EdgeFixtureBackend(windows: windows), visionExtractor: EdgeFixtureVision()
        )
        let missingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-screen-dir-\(UUID().uuidString)").path + "/"
        let error = await #expect(throws: SmithError.self) {
            _ = try await service.captureWindows(
                target: .windowId(17), outPath: missingDir, format: .jpeg,
                options: defaultRender(), config: .default
            )
        }
        #expect(error?.code == "usage_error")
        #expect(error?.exitCode.rawValue == 2)
    }

    private func defaultRender() -> ScreenCaptureRenderOptions {
        ScreenCaptureRenderOptions(
            maxDimension: 256, crop: nil, showCursor: false, includeShadows: false, includeChildWindows: false
        )
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private struct EdgeFixtureBackend: ScreenBackend {
    let windows: [ScreenWindowInfo]
    var failingCaptureIDs: Set<UInt32> = []

    func preflightAccess() -> Bool { true }

    func listWindows(onScreenOnly: Bool) async throws -> [ScreenWindowInfo] {
        onScreenOnly ? windows.filter(\.onScreen) : windows
    }

    func target(windowId: UInt32) async throws -> ScreenTarget {
        guard let info = windows.first(where: { $0.windowId == windowId }) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return ScreenTarget(
            info: info,
            capture: { _ in
                if failingCaptureIDs.contains(windowId) {
                    throw ScreenErrorTranslator.captureFailed
                }
                let context = try #require(CGContext(
                    data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ))
                return try #require(context.makeImage())
            },
            record: { _, _ in throw CocoaError(.featureUnsupported) },
            startReplay: { _ in throw CocoaError(.featureUnsupported) }
        )
    }

    static func window(
        _ id: UInt32, _ app: String, _ bundle: String?, title: String = "Sample",
        width: Double, height: Double, onScreen: Bool = true, layer: Int = 0
    ) -> ScreenWindowInfo {
        ScreenWindowInfo(
            windowId: id, appName: app, bundleId: bundle, pid: 200, title: title,
            frame: ScreenRect(x: 0, y: 0, width: width, height: height), onScreen: onScreen,
            windowLayer: layer
        )
    }
}

private struct EdgeFixtureVision: DocumentVisionExtractor {
    func extractDocument(from url: URL) async throws -> SmithRecognizedDocument { doc() }
    func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument { doc() }

    private func doc() -> SmithRecognizedDocument {
        SmithRecognizedDocument(text: "OK", paragraphs: ["OK"], tables: [], lists: [], barcodes: [])
    }
}
