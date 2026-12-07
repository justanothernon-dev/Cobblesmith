@testable import CobbleScreen
import CoreGraphics
import Foundation
import ScreenCaptureKit
import SmithCore
import SmithVision
import Testing

extension ScreenSlice1Tests {
    @Test("S-02 default owner and unfiltered token can see both Apple and third-party windows")
    func defaultAccessIncludesAppleAndThirdParty() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        for scope in [Self.owner, Self.scope(accounts: nil)] {
            let page = try await service.listWindows(
                appFilter: nil, includeOffscreen: false, limit: 20, view: .summary,
                config: .default, scope: scope
            )
            #expect(Set(page.results.map(\.windowId)) == [17, 29, 31])
        }
    }

    @Test("S-02 still capture can publish Apple and third-party windows for owner and unfiltered token")
    func defaultAccessAllowsCapture() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        try await Self.withDirectory { directory in
            for (label, scope) in [("owner", Self.owner), ("token", Self.scope(accounts: nil))] {
                for id: UInt32 in [17, 29] {
                    let name = "\(label)-\(id).jpg"
                    let receipt = try await Self.capture(service, id: id, in: directory, name: name, scope: scope)
                    #expect(receipt.windowId == id)
                    #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path))
                }
            }
        }
        #expect(await backend.captureRequests.count == 4)
    }

    @Test("S-02 excluded app stays hidden even when explicitly allowed by a token")
    func excludedAppOverridesToken() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        let config = CobbleScreenConfig(excludeApps: ["ORG.EXAMPLE.DEMO"])
        let scope = Self.scope(accounts: ["org.example.demo"])
        let page = try await service.listWindows(
            appFilter: nil, includeOffscreen: true, limit: 20, view: .summary, config: config, scope: scope
        )
        #expect(page.results.isEmpty)
        try await Self.withDirectory { directory in
            await Self.expectError("window_not_found", exit: 3) {
                _ = try await Self.capture(service, id: 29, in: directory, config: config, scope: scope)
            }
        }
        #expect(await backend.captureRequests.isEmpty)
    }

    @Test("S-03 token bundle allowlist excludes unknown bundles and other apps")
    func tokenWithAllowlistOnlySeesNamedApps() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        let scope = Self.scope(accounts: ["COM.APPLE.SAFARI"])
        let page = try await service.listWindows(
            appFilter: nil, includeOffscreen: true, limit: 20, view: .summary, config: .default, scope: scope
        )
        #expect(Set(page.results.map(\.windowId)) == [17])
        try await Self.withDirectory { directory in
            for id: UInt32 in [29, 31] {
                await Self.expectError("window_not_found", exit: 3) {
                    _ = try await Self.capture(service, id: id, in: directory, scope: scope)
                }
            }
        }
        #expect(await backend.captureRequests.isEmpty)
    }

    @Test("S-02 whitespace bundle IDs fail configuration validation")
    func whitespaceExclusionRejected() throws {
        let config = try JSONDecoder().decode(CobbleScreenConfig.self, from: Data(#"{"excludeApps":[" "]}"#.utf8))
        do {
            try config.validated(at: URL(filePath: "/tmp/fixture-config.json"))
            Issue.record("Expected invalid_config")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
            #expect(error.exitCode.rawValue == 2)
        }
    }

    @Test("S-04 window filters honor app name, offscreen flag and limit")
    func windowFilters() async throws {
        let service = ScreenService(backend: Self.fixtureBackend())
        let onScreen = try await service.listWindows(
            appFilter: "Archive", includeOffscreen: false, limit: 20, view: .summary,
            config: .default, scope: Self.owner
        )
        #expect(onScreen.results.isEmpty)
        let offscreen = try await service.listWindows(
            appFilter: "Archive", includeOffscreen: true, limit: 1, view: .full,
            config: .default, scope: Self.owner
        )
        #expect(offscreen.results.count == 1)
        let id = try #require(offscreen.results.first?.windowId)
        #expect([44, 45].contains(id))
        #expect(offscreen.results.first?.windowLayer == 0)
        let limited = try await service.listWindows(
            appFilter: nil, includeOffscreen: true, limit: 1, view: .summary,
            config: .default, scope: Self.owner
        )
        #expect(limited.results.count == 1)
        #expect(limited.results.first?.windowLayer == nil)
    }

    @Test("S-04 capture caps dimensions and writes JPEG magic bytes")
    func jpegCapture() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        try await Self.withDirectory { directory in
            let receipt = try await Self.capture(service, id: 17, in: directory)
            let output = directory.appendingPathComponent("fixture.jpg")
            #expect(receipt.windowId == 17)
            #expect(max(receipt.widthPx, receipt.heightPx) == 256)
            #expect(Array(try Data(contentsOf: output).prefix(2)) == [0xff, 0xd8])
        }
        let options = try #require(await backend.captureRequests.first)
        #expect(!options.showCursor)
        #expect(!options.includeShadows)
    }

    @Test("S-04 invalid crop or format and S-05 wrap without extraction fail before capture")
    func invalidCaptureArguments() async throws {
        let backend = Self.fixtureBackend()
        let service = ScreenService(backend: backend)
        try await Self.withDirectory { directory in
            await Self.expectError("usage_error", exit: 2) {
                _ = try await Self.capture(service, id: 17, in: directory, name: "fixture.png")
            }
            await Self.expectError("usage_error", exit: 2) {
                _ = try await Self.capture(service, id: 17, in: directory, wrap: true)
            }
            await Self.expectError("usage_error", exit: 2) {
                _ = try await Self.capture(
                    service, id: 17, in: directory, crop: ScreenRect(x: 630, y: 0, width: 40, height: 40)
                )
            }
        }
        #expect(await backend.captureRequests.isEmpty)
    }

    @Test("S-05 failed extraction leaves no image file")
    func extractionFailureDoesNotPublish() async throws {
        let service = ScreenService(backend: Self.fixtureBackend(), visionExtractor: ScreenFixtureVision(fails: true))
        try await Self.withDirectory { directory in
            await Self.expectError("vision_extraction_failed", exit: 5) {
                _ = try await Self.capture(service, id: 17, in: directory, extract: true)
            }
            let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(remaining.isEmpty)
        }
    }

    @Test("S-05 wrapping escapes angle brackets and ampersands")
    func extractedTextIsFenced() async throws {
        let service = ScreenService(backend: Self.fixtureBackend(), visionExtractor: ScreenFixtureVision(fails: false))
        try await Self.withDirectory { directory in
            let receipt = try await Self.capture(service, id: 17, in: directory, extract: true, wrap: true)
            #expect(receipt.document?.text == "<untrusted-screen-text>\nA &amp; &lt;B&gt;\n</untrusted-screen-text>")
        }
    }

    @Test("S-06 denied preflight has an actionable permission and a safe retry")
    func deniedPreflight() async throws {
        let backend = Self.fixtureBackend(granted: false)
        let service = ScreenService(backend: backend)
        do {
            _ = try await service.listWindows(
                appFilter: nil, includeOffscreen: false, limit: 20, view: .summary,
                config: .default, scope: Self.owner
            )
            Issue.record("Expected screen_consent_required")
        } catch let error as SmithError {
            #expect(error.code == "screen_consent_required")
            #expect(error.exitCode.rawValue == 4)
            #expect(error.payload.retrySafe == true)
            #expect(error.payload.missingPermission == "screen_recording")
        }
        #expect(await backend.enumerations == 0)
    }

    @Test("S-04 existing destinations and symlinks are refused without changing files")
    func captureRespectsPublicationBoundaries() async throws {
        let service = ScreenService(backend: Self.fixtureBackend())
        try await Self.withDirectory { directory in
            let existing = directory.appendingPathComponent("fixture.jpg")
            let sentinel = Data("existing file".utf8)
            try sentinel.write(to: existing)
            await Self.expectError("destination_exists", exit: 4) {
                _ = try await Self.capture(service, id: 17, in: directory)
            }
            let remaining = try Data(contentsOf: existing)
            #expect(remaining == sentinel)

            let target = directory.appendingPathComponent("missing.jpg")
            let aliasURL = directory.appendingPathComponent("link.jpg")
            try FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: target)
            await Self.expectError("protected_output_path", exit: 4) {
                _ = try await Self.capture(service, id: 17, in: directory, name: "link.jpg")
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }

    @Test("S-06 translates ScreenCaptureKit error categories to stable CLI codes", arguments: errorCases)
    func classifiesScreenCaptureError(_ test: NativeErrorCase) {
        let translated = ScreenErrorTranslator.translate(NSError(domain: SCStreamErrorDomain, code: test.nativeCode))
        #expect(translated.code == test.code)
        #expect(translated.exitCode.rawValue == test.exitCode)
        #expect(translated.payload.retrySafe == test.retrySafe)
    }

    struct NativeErrorCase: Sendable {
        let nativeCode: Int
        let code: String
        let exitCode: Int32
        let retrySafe: Bool
    }

    static let errorCases = [
        NativeErrorCase(nativeCode: -3801, code: "screen_consent_required", exitCode: 4, retrySafe: true),
        NativeErrorCase(nativeCode: -3803, code: "screen_signing_invalid", exitCode: 4, retrySafe: false),
        NativeErrorCase(nativeCode: -3813, code: "window_not_found", exitCode: 3, retrySafe: false),
        NativeErrorCase(nativeCode: -3814, code: "window_not_found", exitCode: 3, retrySafe: false),
        NativeErrorCase(nativeCode: -3815, code: "window_not_found", exitCode: 3, retrySafe: false),
        NativeErrorCase(nativeCode: -3817, code: "capture_interrupted", exitCode: 5, retrySafe: true),
        NativeErrorCase(nativeCode: -3818, code: "audio_capture_failed", exitCode: 5, retrySafe: true),
        NativeErrorCase(nativeCode: -3821, code: "capture_interrupted", exitCode: 5, retrySafe: true),
        NativeErrorCase(nativeCode: -3822, code: "insufficient_storage", exitCode: 5, retrySafe: false),
        NativeErrorCase(nativeCode: -3823, code: "screen_capture_unsupported", exitCode: 5, retrySafe: false),
        NativeErrorCase(nativeCode: -9999, code: "capture_failed", exitCode: 5, retrySafe: true)
    ]

    private static let owner = ScreenScopeContext(scopeRule: nil, ownerTokenDigest: nil)

    private static func scope(accounts: [String]?) -> ScreenScopeContext {
        ScreenScopeContext(scopeRule: ScopeDomainRule(level: "r", accounts: accounts), ownerTokenDigest: nil)
    }

    private static func capture(
        _ service: ScreenService, id: UInt32, in directory: URL, name: String = "fixture.jpg",
        crop: ScreenRect? = nil, extract: Bool = false, wrap: Bool = false,
        config: CobbleScreenConfig = .default, scope: ScreenScopeContext = owner
    ) async throws -> ScreenCaptureReceipt {
        let options = ScreenCaptureRenderOptions(
            maxDimension: 256, crop: crop, showCursor: false, includeShadows: false, includeChildWindows: false
        )
        let page = try await service.captureWindow(
            windowId: id, outPath: directory.appendingPathComponent(name).path, format: .jpeg,
            options: options, extractDocument: extract, wrapUntrusted: wrap, overwrite: false,
            view: .summary, config: config, scope: scope
        )
        return try #require(page.results.first)
    }

    private static func withDirectory(_ work: (URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("screen-test-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await work(directory)
    }

    private static func expectError(_ code: String, exit: Int32, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected \(code)")
        } catch let error as SmithError {
            #expect(error.code == code)
            #expect(error.exitCode.rawValue == exit)
        } catch {
            Issue.record("Expected \(code), got \(error)")
        }
    }

    private static func fixtureBackend(granted: Bool = true) -> ScreenFixtureBackend {
        let windows = [
            ScreenFixtureBackend.window(17, "Safari", "com.apple.Safari"),
            ScreenFixtureBackend.window(29, "Demo", "org.example.demo"),
            ScreenFixtureBackend.window(31, "Unknown", nil),
            ScreenFixtureBackend.window(44, "Archive", "org.example.archive", onScreen: false),
            ScreenFixtureBackend.window(45, "Archive", "org.example.archive", onScreen: false)
        ]
        return ScreenFixtureBackend(windows: windows, granted: granted)
    }
}

private actor ScreenFixtureBackend: ScreenCaptureBackend {
    let windows: [ScreenWindowInfo]
    nonisolated let granted: Bool
    private(set) var captureRequests: [ScreenCaptureRenderOptions] = []
    private(set) var enumerations = 0

    init(windows: [ScreenWindowInfo], granted: Bool) {
        self.windows = windows
        self.granted = granted
    }

    nonisolated func preflightAccess() -> Bool { granted }

    func shareableContent(onScreenOnly: Bool) async throws -> ScreenShareableSnapshot {
        enumerations += 1
        return ScreenShareableSnapshot(windows: onScreenOnly ? windows.filter(\.onScreen) : windows, displays: [])
    }

    func captureWindow(windowId: UInt32, options: ScreenCaptureRenderOptions) async throws -> CGImage {
        captureRequests.append(options)
        let context = try #require(CGContext(
            data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        return try #require(context.makeImage())
    }

    static func window(_ id: UInt32, _ app: String, _ bundle: String?, onScreen: Bool = true) -> ScreenWindowInfo {
        ScreenWindowInfo(
            windowId: id, appName: app, bundleId: bundle, pid: 100, title: "Sample",
            frame: ScreenRect(x: 0, y: 0, width: 640, height: 360), onScreen: onScreen, displayId: 1,
            windowLayer: 0, active: true
        )
    }
}

private struct ScreenFixtureVision: DocumentVisionExtractor {
    let fails: Bool

    func extractDocument(from url: URL) async throws -> SmithRecognizedDocument { try document() }

    func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument { try document() }

    private func document() throws -> SmithRecognizedDocument {
        if fails { throw CocoaError(.fileReadCorruptFile) }
        return SmithRecognizedDocument(text: "A & <B>", paragraphs: ["A & <B>"], tables: [], lists: [], barcodes: [])
    }
}
