// Copyright (c) 2026 Maksym Bilan
// Copyright (c) 2026 snapsift contributors
// Request gating adapted from snapsift PhotoKitImageProvider.swift and photos-macos-mcp ImageExport.swift (MIT).
// Modified for Cobblesmith: typed iCloud errors, degraded/in-cloud tracking and ImageIO JPEG encoding.
import AppKit
import Foundation
import SmithCore
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Renders one compact JPEG preview of a Media Asset via `PHImageManager`.
enum PhotoKitPreviewExporter {
    static let maxDimension: CGFloat = 2048
    static let jpegQuality = 0.85

    /// `maxDimension` caps the longest edge of the encoded JPEG, in pixels.
    static func render(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double,
        maxDimension: CGFloat = Self.maxDimension
    ) async throws -> PhotoPreviewRenderResult {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        let asset = try PhotoKitAssetLookup.require([assetID])[0]
        return try await render(allowNetwork: allowNetwork) { mode in
            try await request(
                asset, mode: mode, allowNetwork: allowNetwork, deadline: deadline, maxDimension: maxDimension
            )
        }
    }

    /// Offline, `.fastFormat` returns the small local thumbnail upscaled and PhotoKit does not flag it as
    /// degraded, so the fallback result is always marked degraded here.
    static func render(
        allowNetwork: Bool,
        request: (PHImageRequestOptionsDeliveryMode) async throws -> PhotoPreviewRenderResult
    ) async throws -> PhotoPreviewRenderResult {
        do {
            return try await request(.highQualityFormat)
        } catch let error as SmithError where !allowNetwork && error.code == "icloud_download_required" {
            let thumbnail = try await request(.fastFormat)
            return PhotoPreviewRenderResult(jpegData: thumbnail.jpegData, degraded: true,
                                            downloadedFromCloud: thumbnail.downloadedFromCloud)
        }
    }

    private static func request(
        _ asset: PHAsset, mode: PHImageRequestOptionsDeliveryMode, allowNetwork: Bool,
        deadline: ContinuousClock.Instant, maxDimension: CGFloat = Self.maxDimension
    ) async throws -> PhotoPreviewRenderResult {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw PhotoKitExportDriver.timedOut() }
        let id = PhotosLibraryIdentityBridge.assetUUID(asset.localIdentifier)
        let coverage = "Resource preview for Media Asset \(id)"
        let downloading = PhotoKitFlag()
        let options = PHImageRequestOptions()
        options.deliveryMode = mode
        options.resizeMode = .fast
        options.isSynchronous = false
        options.isNetworkAccessAllowed = allowNetwork
        options.progressHandler = { _, _, _, _ in downloading.raise() }
        let gate = PhotoKitRequestGate<PhotoPreviewRenderResult>()
        let requestID = PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: maxDimension, height: maxDimension),
            contentMode: .aspectFit,
            options: options
        ) { image, info in
            if allowNetwork, image != nil, info?[PHImageResultIsDegradedKey] as? Bool == true,
               info?[PHImageErrorKey] == nil { return }
            gate.finish(result(image: image, info: info, resource: coverage, allowNetwork: allowNetwork,
                               downloaded: downloading.value, maxDimension: maxDimension))
        }
        return try await gate.value(deadline: deadline) {
            PHImageManager.default().cancelImageRequest(requestID)
        }
    }

    static func result(
        image: NSImage?,
        info: [AnyHashable: Any]?,
        resource: String,
        allowNetwork: Bool,
        downloaded: Bool,
        maxDimension: CGFloat = Self.maxDimension
    ) -> Result<PhotoPreviewRenderResult, Error> {
        if let error = info?[PHImageErrorKey] as? Error {
            return .failure(PhotoKitExportDriver.classify(error, resource: resource))
        }
        if info?[PHImageCancelledKey] as? Bool == true { return .failure(CancellationError()) }
        guard let image else {
            if !allowNetwork, (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                return .failure(PhotosErrorTranslator.downloadRequired(
                    subject: resource, remediation: PhotoKitExportDriver.downloadHint
                ))
            }
            return .failure(SmithError(
                code: "export_failed",
                message: "PhotoKit returned no preview image.",
                exitCode: .runtimeOrUncertainFailure
            ))
        }
        guard let jpeg = jpegData(image, maxDimension: maxDimension) else {
            return .failure(SmithError(
                code: "export_failed",
                message: "Could not encode the preview as JPEG.",
                exitCode: .runtimeOrUncertainFailure
            ))
        }
        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
        return .success(PhotoPreviewRenderResult(jpegData: jpeg, degraded: degraded, downloadedFromCloud: downloaded))
    }

    static func jpegData(_ image: NSImage, maxDimension: CGFloat = Self.maxDimension) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let properties = [kCGImageDestinationLossyCompressionQuality: jpegQuality,
                          kCGImageDestinationImageMaxPixelSize: maxDimension] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, properties)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
