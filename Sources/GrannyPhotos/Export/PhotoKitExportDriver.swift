import Foundation
import GrannyCore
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
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult {
        try await PhotoKitPreviewExporter.render(
            assetID: assetID,
            allowNetwork: allowNetwork,
            timeoutSeconds: timeoutSeconds
        )
    }

    static func fetchAsset(_ assetID: String) throws -> PHAsset {
        let localID = assetID.contains("/L0/") ? assetID : "\(PhotosLibraryIdentityBridge.assetUUID(assetID))/L0/001"
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: options).firstObject else {
            throw GrannyError(
                code: "not_found",
                message: "Media Asset \(assetID) is not in the System Photo Library.",
                exitCode: .notFound
            )
        }
        return asset
    }

    /// Classifies PhotoKit failures into typed export errors at the adapter boundary.
    static func classify(_ error: Error) -> GrannyError {
        if let granny = error as? GrannyError { return granny }
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain {
            switch nsError.code {
            case PHPhotosError.Code.networkAccessRequired.rawValue:
                return cloudDownloadRequired()
            case PHPhotosError.Code.networkError.rawValue:
                return GrannyError(
                    code: "icloud_network_failed",
                    message: "iCloud download failed because of a network error.",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: true
                )
            default:
                break
            }
        }
        return GrannyError(
            code: "export_failed",
            message: "PhotoKit export failed: \(nsError.domain) \(nsError.code).",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    static func cloudDownloadRequired() -> GrannyError {
        GrannyError(
            code: "icloud_download_required",
            message: "The requested media is stored in iCloud and is not available on this Mac.",
            exitCode: .permissionOrGuardBlocked,
            remediation: "Re-run with --download to fetch original media from iCloud."
        )
    }

    static func timedOut() -> GrannyError {
        GrannyError(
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

    func install(_ continuation: CheckedContinuation<Value, Error>) {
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

    /// Fails the request with `icloud_download_timed_out` after `seconds` and runs `cancel` to stop PhotoKit.
    func armTimeout(seconds: Double, cancel: @escaping @Sendable () -> Void) {
        let task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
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
