import Darwin
import Foundation
@preconcurrency import ScreenCaptureKit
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
        let target = try await ScreenVideoGate.permittedTarget(windowId, backend: backend, config: config, scope: scope)
        let published = try await ScreenVideoPublisher.publish(
            outPath: outPath, format: options.format, overwrite: overwrite, homeDirectoryURL: homeDirectoryURL
        ) { temp in
            if let liveWindow = target.nativeWindow, let liveVideo = videoBackend as? LiveScreenVideoBackend {
                return try await liveVideo.recordWindow(nativeWindow: liveWindow, options: options, tempURL: temp)
            }
            return try await videoBackend.recordWindow(windowId: windowId, options: options, tempURL: temp)
        }
        return ScreenRecordingReceipt(
            path: published.url.path, format: options.format, durationSeconds: published.durationSeconds,
            bytes: published.bytes, audio: nil, windowId: windowId, appName: target.info.appName,
            bundleId: target.info.bundleId, sessionId: nil
        )
    }
}

/// The access checks a Window Recording and a Replay Buffer share before any stream opens.
enum ScreenVideoGate {
    struct AuthorizedTarget: @unchecked Sendable {
        let info: ScreenWindowInfo
        let nativeWindow: SCWindow?
    }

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

    static func permittedTarget(
        _ windowId: UInt32, backend: any ScreenCaptureBackend, config: CobbleScreenConfig, scope: ScreenScopeContext
    ) async throws -> AuthorizedTarget {
        guard backend.preflightAccess() else { throw ScreenErrorTranslator.consentRequired }
        let target: AuthorizedTarget
        if let live = backend as? LiveScreenCaptureBackend {
            let resolved = try await live.nativeWindow(windowId)
            target = AuthorizedTarget(info: resolved.info, nativeWindow: resolved.window)
        } else {
            let info = try await backend.target(windowId).info
            target = AuthorizedTarget(info: info, nativeWindow: nil)
        }
        guard ScreenAccessPolicy.isWindowPermitted(bundleId: target.info.bundleId, config: config, scope: scope) else {
            throw ScreenErrorTranslator.windowNotFound
        }
        return target
    }
}

/// Stages video beside its destination under a pinned directory descriptor and publishes atomically.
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
        // Refuse an existing target before spending the capture, and pin the destination directory across staging.
        if !overwrite, FileManager.default.fileExists(atPath: url.path) { throw policy.destinationExists(url) }
        let directory = url.deletingLastPathComponent()
        let outputFD = try SmithPathSafety.openOutputDirectory(directory, ioError: { reason in
            policy.publishFailed("Could not open the export directory: \(String(cString: strerror(reason))).")
        })
        defer { close(outputFD) }
        // ScreenCaptureKit creates this file itself and picks the container from its extension.
        let tempName = ".cobble-export-\(UUID().uuidString).\(format.rawValue)"
        let temp = directory.appendingPathComponent(tempName)
        defer { _ = unlinkat(outputFD, tempName, 0) }
        let metrics = try await produce(temp)
        try Task.checkCancellation()
        var info = stat()
        guard fstatat(outputFD, tempName, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_size > 0 else {
            throw ScreenErrorTranslator.captureFailed
        }
        let context = SmithPublishPinnedContext(directory: directory, outputFD: outputFD, scratch: directory,
                                                overwrite: overwrite, policy: policy)
        try SmithPublishedFile.publishAll([.init(temp: temp, destination: url)], context: context)
        return Published(url: url, durationSeconds: metrics.durationSeconds, bytes: Int(info.st_size))
    }
}
