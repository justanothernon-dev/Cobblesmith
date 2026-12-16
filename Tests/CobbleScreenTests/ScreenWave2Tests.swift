@testable import CobbleScreen
import CoreGraphics
import Foundation
import SmithCore
import SmithVision
import Testing

@Suite("Screen Wave 2 targeting, default OCR, and Replay Buffer ergonomics")
struct ScreenWave2Tests {
    @Test("Wave 2 windows JSON omits onScreen when true and emits onScreen false only for offscreen windows")
    func windowJsonOmitsDefaultOnScreen() async throws {
        let service = ScreenService(backend: Wave2FixtureBackend())
        let page = try await service.listWindows(appFilter: nil, onScreenOnly: false, limit: 20, config: .default)
        let onScreenWindow = try #require(page.results.first { $0.windowId == 17 })
        let offscreenWindow = try #require(page.results.first { $0.windowId == 44 })

        let onScreenJSON = try #require(String(data: try JSONEncoder().encode(onScreenWindow), encoding: .utf8))
        #expect(!onScreenJSON.contains("\"onScreen\""))
        #expect(!onScreenJSON.contains("windowLayer"))
        #expect(!onScreenJSON.contains("active"))

        let offscreenJSON = try #require(String(data: try JSONEncoder().encode(offscreenWindow), encoding: .utf8))
        #expect(offscreenJSON.contains("\"onScreen\":false"))

        let decodedOnScreen = try JSONDecoder().decode(ScreenWindowInfo.self, from: Data(onScreenJSON.utf8))
        #expect(decodedOnScreen.onScreen == true)
        let decodedOffscreen = try JSONDecoder().decode(ScreenWindowInfo.self, from: Data(offscreenJSON.utf8))
        #expect(decodedOffscreen.onScreen == false)
    }

    @Test("Wave 2 capture --no-ocr skips Vision extraction")
    func captureNoOCRSkipsVision() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = ScreenService(backend: Wave2FixtureBackend(), visionExtractor: Wave2FixtureVision(fails: true))
        let render = ScreenCaptureRenderOptions(
            maxDimension: 256, crop: nil, showCursor: false, includeShadows: false, includeChildWindows: false
        )
        let page = try await service.captureWindows(
            target: .windowId(17), outPath: dir.appendingPathComponent("shot.jpg").path, format: .jpeg,
            options: render, extractDocument: false, wrapUntrusted: false, overwrite: false, config: .default
        )
        let receipt = try #require(page.results.first)
        #expect(receipt.document == nil)
        #expect(receipt.dimensions == "256x144")
    }

    @Test("Wave 2 capture with --app captures one or all matching windows and defaults to 0700 temp dir")
    func captureAppTargetingAndMultiWindow() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let service = ScreenService(
            backend: Wave2FixtureBackend(), visionExtractor: Wave2FixtureVision(fails: false),
            temporaryDirectoryURL: tempRoot
        )
        let render = ScreenCaptureRenderOptions(
            maxDimension: 256, crop: nil, showCursor: false, includeShadows: false, includeChildWindows: false
        )

        // Single-window --app match with omitted --out saves into <tmp>/cobble-screen/ (0700).
        let single = try await service.captureWindows(
            target: .app("Safari", title: nil), outPath: nil, format: .jpeg, options: render, config: .default
        )
        let singleReceipt = try #require(single.results.first)
        let singlePath = try #require(singleReceipt.path)
        #expect(single.results.count == 1)
        #expect(singleReceipt.windowId == 17)
        #expect(singlePath.contains("/cobble-screen/safari-17-"))
        #expect(singlePath.hasSuffix(".jpg"))
        #expect(FileManager.default.fileExists(atPath: singlePath))
        let attrs = try FileManager.default.attributesOfItem(
            atPath: tempRoot.appendingPathComponent("cobble-screen").path
        )
        #expect((attrs[.posixPermissions] as? Int) == 0o700)

        // Multi-window --app match saves all matching windows (on-screen first, then offscreen) into existing dir.
        let outDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outDir) }
        let multi = try await service.captureWindows(
            target: .app("Archive", title: nil), outPath: outDir.path, format: .png,
            options: render, config: .default
        )
        #expect(multi.results.map(\.windowId) == [45, 44])
        for receipt in multi.results {
            let path = try #require(receipt.path)
            #expect(path.hasSuffix(".png"))
            #expect(FileManager.default.fileExists(atPath: path))
        }

        // Multi-window --app match with a single file path rejects with exit 2.
        let fileErr = await #expect(throws: SmithError.self) {
            _ = try await service.captureWindows(
                target: .app("Archive", title: nil), outPath: tempRoot.appendingPathComponent("one.jpg").path,
                format: .jpeg, options: render, config: .default
            )
        }
        #expect(fileErr?.code == "usage_error")
        #expect(fileErr?.exitCode.rawValue == 2)

        // --title narrows to a single matching window (case-insensitive).
        let narrowed = try await service.captureWindows(
            target: .app("Archive", title: "alpha"), outPath: nil, format: .jpeg, options: render, config: .default
        )
        #expect(narrowed.results.map(\.windowId) == [44])
    }

    @Test("Wave 2 record supports --app, optional --out, and exit 10 ambiguous_target on multiple matches")
    func recordAppTargetingAndAmbiguity() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let screen = ScreenService(backend: Wave2FixtureBackend(), temporaryDirectoryURL: tempRoot)
        let options = ScreenRecordOptions(
            durationSeconds: 3, format: .mp4, fps: 30, maxDimension: 1920,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )

        let ambiguous = await #expect(throws: SmithError.self) {
            _ = try await screen.recordWindow(
                target: .app("Archive", title: nil), outPath: nil, options: options, overwrite: false, config: .default
            )
        }
        #expect(ambiguous?.code == "ambiguous_target")
        #expect(ambiguous?.exitCode.rawValue == 10)
        #expect(ambiguous?.candidates?.map(\.id) == ["45", "44"])

        let receipt = try await screen.recordWindow(
            target: .app("Archive", title: "alpha"), outPath: nil, options: options, overwrite: false, config: .default
        )
        #expect(receipt.windowId == 44)
        #expect(receipt.durationSeconds == 2.4)
        #expect(receipt.path.contains("/cobble-screen/archive-44-"))
        #expect(receipt.path.hasSuffix(".mp4"))
        #expect(FileManager.default.fileExists(atPath: receipt.path))
    }

    @Test("Wave 2 buffer start supports --app/ambiguity and export supports optional --out and --stop")
    func replayAppTargetingDefaultOutAndStop() async throws {
        let tempRoot = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let replay = Wave2FixtureReplay()
        let service = ScreenWarmService(
            backend: Wave2FixtureBackend(replay: replay), temporaryDirectoryURL: tempRoot
        )
        let options = ScreenBufferStartOptions(
            fps: 30, maxDimension: 1920, lifetimeSeconds: 300,
            showCursor: false, includeShadows: false, includeChildWindows: false
        )

        let ambiguous = await #expect(throws: SmithError.self) {
            _ = try await service.start(target: .app("Archive", title: nil), options: options, config: .default)
        }
        #expect(ambiguous?.code == "ambiguous_target")
        #expect(ambiguous?.exitCode.rawValue == 10)
        #expect(ambiguous?.candidates?.map(\.id) == ["45", "44"])

        let started = try await service.start(
            target: .app("Safari", title: nil), options: options, config: .default
        )
        #expect(started.windowId == 17)

        let receipt = try await service.exportClip(
            outPath: nil, seconds: 5, sessionId: started.sessionId, stopAfterExport: true,
            overwrite: false, config: .default
        )
        #expect(receipt.path.contains("/cobble-screen/replay-"))
        #expect(receipt.path.hasSuffix(".mp4"))
        #expect(receipt.durationSeconds == 1.3)
        #expect(FileManager.default.fileExists(atPath: receipt.path))
        #expect(!service.hasActiveBackgroundWork)
        #expect(await service.status() == nil)
        #expect(await replay.stopCount == 1)
    }

    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private struct Wave2FixtureBackend: ScreenBackend {
    var replay = Wave2FixtureReplay()

    private var windows: [ScreenWindowInfo] {
        [
            ScreenWindowInfo(
                windowId: 17, appName: "Safari", bundleId: "com.apple.Safari", pid: 100, title: "Start Page",
                frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: true
            ),
            ScreenWindowInfo(
                windowId: 44, appName: "Archive", bundleId: "org.example.archive", pid: 101, title: "Alpha",
                frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: false
            ),
            ScreenWindowInfo(
                windowId: 45, appName: "Archive", bundleId: "org.example.archive", pid: 101, title: "Beta Notes",
                frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: true
            )
        ]
    }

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
                let context = try #require(CGContext(
                    data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ))
                return try #require(context.makeImage())
            },
            record: { _, tempURL in
                try Data("synthetic video".utf8).write(to: tempURL)
                return ScreenRecordingMetrics(durationSeconds: 2.36)
            },
            startReplay: { _ in replay }
        )
    }
}

private actor Wave2FixtureReplay: ScreenReplayHandle {
    private(set) var stopCount = 0

    func exportClip(to tempURL: URL, durationSeconds: Double) async throws -> ScreenRecordingMetrics {
        try Data("synthetic replay".utf8).write(to: tempURL)
        return ScreenRecordingMetrics(durationSeconds: 1.26)
    }

    func stop() async { stopCount += 1 }
}

private struct Wave2FixtureVision: DocumentVisionExtractor {
    let fails: Bool

    func extractDocument(from url: URL) async throws -> SmithRecognizedDocument { try document() }
    func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument { try document() }

    private func document() throws -> SmithRecognizedDocument {
        if fails { throw CocoaError(.fileReadCorruptFile) }
        return SmithRecognizedDocument(text: "A & <B>", paragraphs: ["A & <B>"], tables: [], lists: [], barcodes: [])
    }
}
