import Darwin
import Foundation
import SmithCore

extension ScreenService {
    public func recordWindow(
        windowId: UInt32, outPath: String, options: ScreenRecordOptions, overwrite: Bool,
        config: CobbleScreenConfig
    ) async throws -> ScreenRecordingReceipt {
        try options.validate(windowId: windowId, out: outPath)
        let target = try await ScreenAccessPolicy.permittedTarget(windowId: windowId, backend: backend, config: config)
        let published = try await ScreenVideoPublisher.publish(
            outPath: outPath, format: options.format, overwrite: overwrite, homeDirectoryURL: homeDirectoryURL
        ) { temp in
            try await target.record(options, temp)
        }
        return ScreenRecordingReceipt(
            path: published.url.path, format: options.format, durationSeconds: published.durationSeconds,
            bytes: published.bytes, windowId: windowId, appName: target.info.appName,
            bundleId: target.info.bundleId, sessionId: nil
        )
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
        let directory = url.deletingLastPathComponent()
        let outputFD = try SmithPathSafety.openOutputDirectory(directory, ioError: { reason in
            policy.publishFailed("Could not open the export directory: \(String(cString: strerror(reason))).")
        })
        defer { close(outputFD) }
        var existing = stat()
        if !overwrite, fstatat(outputFD, url.lastPathComponent, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            throw policy.destinationExists(url)
        }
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
