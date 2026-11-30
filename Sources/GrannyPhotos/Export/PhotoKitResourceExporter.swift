// Copyright (c) 2026 PhotosIndex contributors
// Streaming pattern adapted from photosindex-macos PhotoKitAssetMaterializer.swift (MIT).
// Modified for GrannySwift: async once-gated continuation, local-only by default, typed iCloud errors.
import Foundation
import GrannyCore
import Photos

/// Streams one exact `PHAssetResource` into a staged file via `PHAssetResourceManager.requestData`.
enum PhotoKitResourceExporter {
    static func stream(
        assetID: String,
        resourceID: String,
        destinationURL: URL,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        let asset = try PhotoKitAssetLookup.require([assetID])[0]
        let resources = PHAssetResource.assetResources(for: asset)
        // Must match the descriptor IDs built in `LivePhotosLibraryEngine.mapAsset`.
        guard let resource = resources.enumerated().first(where: { index, res in
            "\(index):\(res.type.rawValue):\(res.originalFilename)" == resourceID
        })?.element else {
            throw GrannyError(
                code: "not_found",
                message: "Resource \(resourceID) no longer exists on Media Asset \(assetID).",
                exitCode: .notFound
            )
        }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw PhotoKitExportDriver.timedOut() }
        let id = PhotosLibraryIdentityBridge.assetUUID(assetID)
        let coverage = "Resource \(LivePhotosLibraryEngine.roleName(for: resource)) for Media Asset \(id)"
        let sink = try ResourceFileSink(url: destinationURL)
        let downloading = PhotoKitFlag()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork
        options.progressHandler = { _ in downloading.raise() }
        let gate = PhotoKitRequestGate<Bool>()
        let manager = PHAssetResourceManager.default()
        let requestID = manager.requestData(for: resource, options: options) { data in
            sink.append(data)
        } completionHandler: { error in
            let writeError = sink.close()
            if let failure = error ?? writeError {
                gate.finish(.failure(PhotoKitExportDriver.classify(failure, resource: coverage)))
            } else {
                gate.finish(.success(downloading.value))
            }
        }
        return try await gate.value(deadline: deadline) {
            PHAssetResourceManager.default().cancelDataRequest(requestID)
            _ = sink.close()
        }
    }
}

/// Serializes PhotoKit data chunks into the staged file and stops writing once closed.
private final class ResourceFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: FileHandle?
    private var writeError: Error?

    init(url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        self.handle = handle
    }

    func append(_ data: Data) {
        lock.withLock {
            guard let handle, writeError == nil else { return }
            do { try handle.write(contentsOf: data) } catch { writeError = error }
        }
    }

    func close() -> Error? {
        lock.withLock {
            if let handle {
                do { try handle.close() } catch where writeError == nil { writeError = error } catch {}
            }
            handle = nil
            return writeError
        }
    }
}
