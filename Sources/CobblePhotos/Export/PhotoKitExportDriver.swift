import Foundation
import SmithCore
import Photos

/// Live PhotoKit export path behind `LivePhotosLibraryEngine`: asset lookup, error mapping and request gating.
enum PhotoKitExportDriver {
    static func streamResource(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool {
        try await PhotoKitResourceExporter.stream(
            assetID: assetID,
            resourceID: resourceID,
            destinationURL: destinationURL,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds
        )
    }

    static func renderPreviewJPEG(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double,
        maxDimension: Int? = nil
    ) async throws -> PhotoPreviewRenderResult {
        try await PhotoKitPreviewExporter.render(
            assetID: assetID,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds,
            maxDimension: maxDimension.map { CGFloat($0) } ?? PhotoKitPreviewExporter.maxDimension
        )
    }

    /// Classifies PhotoKit failures into typed export errors at the adapter boundary.
    static func classify(_ error: Error, resource: String) -> SmithError {
        if let smithError = error as? SmithError { return smithError }
        let nsError = error as NSError
        if let access = PhotosErrorTranslator.accessError(nsError, subject: resource, downloadHint: downloadHint) {
            return access
        }
        return SmithError(
            code: "export_failed",
            message: "PhotoKit export failed: \(nsError.domain) \(nsError.code).",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    static let downloadHint = "Re-run with --download to fetch media from iCloud."

    static func timedOut() -> SmithError {
        SmithError(
            code: "icloud_download_timed_out",
            message: "PhotoKit did not finish the export request before the timeout; the request was cancelled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Re-run with a longer --timeout.",
            retrySafe: true
        )
    }
}

/// Resumes one continuation exactly once: from the PhotoKit callback or from the timeout, whichever comes first.
final class PhotoKitRequestGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pending: Result<Value, Error>?
    private var finished = false
    private var timer: Task<Void, Never>?

    private func install(_ continuation: CheckedContinuation<Value, Error>) {
        let early: Result<Value, Error>? = lock.withLock {
            if let pending { return pending }
            self.continuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    /// Returns `true` when this call delivered the result; later calls are ignored.
    @discardableResult
    func finish(_ result: Result<Value, Error>) -> Bool {
        let taken: (CheckedContinuation<Value, Error>?, Task<Void, Never>?)? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let waiting = continuation
            continuation = nil
            if waiting == nil { pending = result }
            return (waiting, timer)
        }
        guard let taken else { return false }
        taken.1?.cancel()
        taken.0?.resume(with: result)
        return true
    }

    func value(deadline: ContinuousClock.Instant, cancel: @escaping @Sendable () -> Void) async throws -> Value {
        armTimeout(deadline: deadline, cancel: cancel)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { install($0) }
        } onCancel: {
            if self.finish(.failure(CancellationError())) { cancel() }
        }
    }

    /// Fails the request with `icloud_download_timed_out` at the asset deadline and runs `cancel` to stop PhotoKit.
    private func armTimeout(deadline: ContinuousClock.Instant, cancel: @escaping @Sendable () -> Void) {
        let task = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            if self.finish(.failure(PhotoKitExportDriver.timedOut())) { cancel() }
        }
        let alreadyDone = lock.withLock {
            timer = task
            return finished
        }
        if alreadyDone { task.cancel() }
    }
}

/// Thread-safe Boolean flag set from PhotoKit progress callbacks.
final class PhotoKitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var value: Bool { lock.withLock { raised } }

    func raise() { lock.withLock { raised = true } }
}
