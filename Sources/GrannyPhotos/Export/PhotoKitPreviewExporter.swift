// Request gating adapted from snapsift PhotoKitImageProvider.swift and photos-macos-mcp ImageExport.swift (MIT).
// Modified for GrannySwift: typed iCloud errors, degraded/in-cloud tracking and ImageIO JPEG encoding.
import AppKit
import Foundation
import GrannyCore
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Renders one compact JPEG preview of a Media Asset via `PHImageManager`.
enum PhotoKitPreviewExporter {
    static let maxDimension: CGFloat = 2048
    static let jpegQuality = 0.85

    static func render(
        assetID: String,
        allowNetwork: Bool,
        timeoutSeconds: Double
    ) async throws -> PhotoPreviewRenderResult {
        let asset = try PhotoKitExportDriver.fetchAsset(assetID)
        let downloading = PhotoKitFlag()
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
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
            gate.finish(result(image: image, info: info, allowNetwork: allowNetwork, downloaded: downloading.value))
        }
        gate.armTimeout(seconds: timeoutSeconds) {
            PHImageManager.default().cancelImageRequest(requestID)
        }
        return try await withCheckedThrowingContinuation { gate.install($0) }
    }

    private static func result(
        image: NSImage?,
        info: [AnyHashable: Any]?,
        allowNetwork: Bool,
        downloaded: Bool
    ) -> Result<PhotoPreviewRenderResult, Error> {
        if let error = info?[PHImageErrorKey] as? Error {
            return .failure(PhotoKitExportDriver.classify(error))
        }
        let inCloud = (info?[PHImageResultIsInCloudKey] as? Bool) == true
        guard let image else {
            if inCloud && !allowNetwork { return .failure(PhotoKitExportDriver.cloudDownloadRequired()) }
            return .failure(GrannyError(
                code: "export_failed",
                message: "PhotoKit returned no preview image.",
                exitCode: .runtimeOrUncertainFailure
            ))
        }
        guard let jpeg = jpegData(image) else {
            return .failure(GrannyError(
                code: "export_failed",
                message: "Could not encode the preview as JPEG.",
                exitCode: .runtimeOrUncertainFailure
            ))
        }
        let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) == true
        return .success(PhotoPreviewRenderResult(jpegData: jpeg, degraded: degraded, downloadedFromCloud: downloaded))
    }

    private static func jpegData(_ image: NSImage) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        let properties = [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, properties)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
