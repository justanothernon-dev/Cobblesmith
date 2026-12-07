import Darwin
import Foundation
import SmithCore

extension ScreenService {
    // The recording route supplies all the caller's capture and publication options.
    // swiftlint:disable:next function_parameter_count
    public func recordWindow(
        windowId: UInt32, outPath: String, options: ScreenRecordOptions, overwrite: Bool,
        config: CobbleScreenConfig, scope: ScreenScopeContext, videoBackend: any ScreenVideoBackend
    ) async throws -> ScreenRecordingReceipt {
        try options.validate(windowId: windowId, out: outPath)
        try ScreenVideoGate.requireVideoOnly(audio: options.audio, scope: scope)
        let window = try await ScreenVideoGate.permittedWindow(windowId, backend: backend, config: config,
                                                               scope: scope)
        let published = try await ScreenVideoPublisher.publish(
            outPath: outPath, format: options.format, overwrite: overwrite, homeDirectoryURL: homeDirectoryURL
        ) { temp in
            try await videoBackend.recordWindow(windowId: windowId, options: options, tempURL: temp)
        }
        return ScreenRecordingReceipt(
            path: published.url.path, format: options.format, durationSeconds: published.durationSeconds,
            bytes: published.bytes, audio: nil, windowId: windowId, appName: window.appName,
            bundleId: window.bundleId, sessionId: nil
        )
    }
}

/// The access checks a Window Recording and a Replay Buffer share before any stream opens.
enum ScreenVideoGate {
    /// A live check found that single-window capture also records other apps' audio, so both paths are video-only.
    static func requireVideoOnly(audio: Bool, scope: ScreenScopeContext) throws {
        guard audio else { return }
        guard scope.isOwner else {
            throw SmithError(code: "scope_denied", message: "A Scope Token cannot request --audio.",
                             exitCode: .permissionOrGuardBlocked)
        }
        throw SmithError(
            code: "screen_capture_unsupported",
            message: "Audio capture is unavailable because macOS mixes other apps' audio into a window capture.",
            exitCode: .runtimeOrUncertainFailure, remediation: "Run the command again without --audio."
        )
    }

    static func permittedWindow(
        _ windowId: UInt32, backend: any ScreenCaptureBackend, config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> ScreenWindowInfo {
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let window = try await backend.target(windowId).info
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: window.bundleId, config: config, scope: scope) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return window
    }
}

/// Stages video beside its destination and publishes it only once the producer has finished the file.
enum ScreenVideoPublisher {
    struct Published: Sendable {
        let url: URL
        let durationSeconds: Double
        let bytes: Int
    }

    static func publish(
        outPath: String, format: ScreenVideoFormat, overwrite: Bool, homeDirectoryURL: URL,
        produce: @Sendable (URL) async throws -> ScreenRecordingMetrics
    ) async throws -> Published {
        let url = try SmithPathSafety.validatedOutputFile(outPath, context: .init(homeDirectories: [homeDirectoryURL]))
        let policy = SmithPublishErrorPolicy.standard
        // Refuse an existing target before spending the capture, and walk the directory without following links.
        if !overwrite, FileManager.default.fileExists(atPath: url.path) { throw policy.destinationExists(url) }
        let directory = url.deletingLastPathComponent()
        close(try SmithPathSafety.openOutputDirectory(directory, ioError: { reason in
            policy.publishFailed("Could not open the export directory: \(String(cString: strerror(reason))).")
        }))
        // ScreenCaptureKit creates this file itself and picks the container from its extension.
        let temp = directory.appendingPathComponent(".cobble-export-\(UUID().uuidString).\(format.rawValue)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let metrics = try await produce(temp)
        try Task.checkCancellation()
        let size = try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int
        try SmithPublishedFile.commit([.init(temp: temp, destination: url)], overwrite: overwrite)
        return Published(url: url, durationSeconds: metrics.durationSeconds, bytes: size ?? metrics.bytes)
    }
}
