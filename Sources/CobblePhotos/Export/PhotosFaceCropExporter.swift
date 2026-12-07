import CoreGraphics
import Darwin
import Foundation
import SmithCore
import ImageIO
import UniformTypeIdentifiers

struct PhotosFaceCropCandidate {
    let assetID: String
    let faceBox: PhotoBoundingBox?
    let bodyBox: PhotoBoundingBox?
    let captureDate: Date?
    let duplicateGroup: Int64?
}

struct PhotosFaceCropExporter {
    let engine: any PhotosLibraryEngine
    let request: PhotosPeopleCropExportRequest

    struct Cluster {
        let person: PhotoPersonInfo
        let candidates: [PhotosFaceCropCandidate]
    }

    private struct Selection {
        var crops: [PhotoExportedFaceCrop] = []
        var hashes: [UInt64] = []
        var duplicateGroups: Set<Int64> = []
        var skippedDuplicates = 0

        func warning(clusterID: String, request: PhotosPeopleCropExportRequest) -> String? {
            guard crops.count < request.samples else { return nil }
            let (availability, hint) = request.download ? ("distinct", "")
                : ("distinct local full-quality", " Pass --download to fetch full-quality previews from iCloud.")
            return "Person or Face Cluster \(clusterID): exported \(crops.count) of \(request.samples) "
                + "requested crops because too few \(availability) previews were available." + hint
        }
    }

    func run(
        _ clusters: [Cluster], in directory: URL
    ) async throws -> (people: [PhotoPersonInfo], warnings: [String]) {
        let output = try SmithPathSafety.openOutputDirectory(
            directory, policy: SmithPublishErrorPolicy.standard.pathErrors
        )
        defer { close(output) }
        let scratch = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: directory, create: true)
        var files: [SmithPublishedFile.Stage] = []
        defer {
            for file in files { unlink(file.temp.path) }
            rmdir(scratch.path)
        }
        let stage = { (data: Data, filename: String) throws -> String in
            let destination = try SmithPathSafety.childURL(in: directory, filename: filename)
            let temp = try SmithPublishedFile.makeTemporaryFile(in: scratch, contents: data)
            files.append(.init(temp: temp, destination: destination))
            return destination.path
        }
        var people: [PhotoPersonInfo] = []
        var warnings: [String] = []
        for cluster in clusters {
            let selection = try await select(cluster, stage: stage)
            people.append(cluster.person.withCrops(selection.crops, skippedDuplicates: selection.skippedDuplicates))
            if let warning = selection.warning(clusterID: cluster.person.id, request: request) {
                warnings.append(warning)
            }
        }
        warnings += try SmithPublishedFile.publishAll(
            files, context: .init(directory: directory, outputFD: output, scratch: scratch,
                           overwrite: request.overwrite, policy: PhotosExportCoordinator.publishPolicy)
        )
        return (people, warnings)
    }

    private func select(
        _ cluster: Cluster, stage: (Data, String) throws -> String
    ) async throws -> Selection {
        var selection = Selection()
        for candidate in cluster.candidates {
            try Task.checkCancellation()
            if let group = candidate.duplicateGroup, selection.duplicateGroups.contains(group) {
                selection.skippedDuplicates += 1
                continue
            }
            guard let preview = try await preview(for: candidate.assetID) else { continue }
            // Offline, a degraded preview is an upscaled thumbnail: try the next candidate instead.
            if preview.degraded, !request.download { continue }
            let image = try PhotosFaceCropImage.decode(preview.jpegData)
            let hash = try PhotosFaceCropImage.differenceHash(image)
            if selection.hashes.contains(where: { PhotosFaceCropImage.isDuplicate(hash, of: $0) }) {
                selection.skippedDuplicates += 1
                continue
            }
            let prefix = "\(cluster.person.id)_\(candidate.assetID)"
            let crop = try PhotosFaceCropImage.crop(image, around: candidate.faceBox ?? candidate.bodyBox,
                                                    size: request.cropSize)
            let cropPath = try stage(PhotosFaceCropImage.jpeg(crop), prefix + "_crop.jpg")
            let contextPath = request.includeContext
                ? try stage(PhotosFaceCropImage.jpeg(image), prefix + "_context.jpg") : nil
            selection.crops.append(PhotoExportedFaceCrop(
                assetId: candidate.assetID, cropPath: cropPath, contextPath: contextPath,
                faceBox: candidate.faceBox, captureDate: candidate.captureDate,
                degraded: preview.degraded, downloadedFromCloud: preview.downloadedFromCloud
            ))
            selection.hashes.append(hash)
            if let group = candidate.duplicateGroup { selection.duplicateGroups.insert(group) }
            if selection.crops.count == request.samples { break }
        }
        return selection
    }

    private static let skippablePreviewErrors: Set<String> = [
        "icloud_download_required", "icloud_download_timed_out", "not_found", "export_failed"
    ]

    private func preview(for assetID: String) async throws -> PhotoPreviewRenderResult? {
        do {
            return try await engine.renderPreviewJPEG(
                assetID: assetID, allowNetwork: request.download,
                timeoutSeconds: min(request.timeoutSeconds, Double(Int64.max).nextDown)
            )
        } catch let error as SmithError where Self.skippablePreviewErrors.contains(error.code) {
            return nil
        }
    }
}

/// ImageIO returns an upright preview, matching the decoder's displayed-orientation coordinates.
enum PhotosFaceCropImage {
    static func decode(_ data: Data) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(PhotoKitPreviewExporter.maxDimension)
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw imageError("decode the preview JPEG")
        }
        return image
    }

    static func cropRect(width: Int, height: Int, around box: PhotoBoundingBox?) -> CGRect {
        let imageWidth = CGFloat(width)
        let imageHeight = CGFloat(height)
        let minSide = min(imageWidth, imageHeight)
        let padded = box.map { 2 * max($0.width * imageWidth, $0.height * imageHeight) } ?? minSide
        let side = min(minSide, max(1, padded.rounded(.up)))
        let centerX = box.map { ($0.originX + $0.width / 2) * imageWidth } ?? imageWidth / 2
        let centerY = box.map { ($0.originY + $0.height / 2) * imageHeight } ?? imageHeight / 2
        let left = min(imageWidth - side, max(0, (centerX - side / 2).rounded()))
        let top = min(imageHeight - side, max(0, (centerY - side / 2).rounded()))
        return CGRect(x: left, y: top, width: side, height: side)
    }

    static func crop(_ image: CGImage, around box: PhotoBoundingBox?, size: Int) throws -> CGImage {
        let rect = cropRect(width: image.width, height: image.height, around: box)
        guard let cropped = image.cropping(to: rect),
              let context = CGContext(
                  data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else {
            throw imageError("create the face crop")
        }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let output = context.makeImage() else { throw imageError("scale the face crop") }
        return output
    }

    static func differenceHash(_ image: CGImage) throws -> UInt64 {
        let width = 9
        let height = 8
        guard let gray = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let bytes = gray.data else {
            throw imageError("compute the preview difference hash")
        }
        gray.interpolationQuality = .high
        gray.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        var hash: UInt64 = 0
        for row in 0..<height {
            for column in 0..<(width - 1) {
                let index = row * width + column
                hash = (hash << 1) | (pixels[index] < pixels[index + 1] ? 1 : 0)
            }
        }
        return hash
    }

    static func isDuplicate(_ hash: UInt64, of acceptedHash: UInt64) -> Bool {
        (hash ^ acceptedHash).nonzeroBitCount <= 6
    }

    static func jpeg(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let type = UTType.jpeg.identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else {
            throw imageError("create the JPEG destination")
        }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: PhotoKitPreviewExporter.jpegQuality
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw imageError("encode the crop export JPEG") }
        return data as Data
    }

    private static func imageError(_ operation: String) -> SmithError {
        SmithError(code: "export_failed", message: "Could not \(operation).", exitCode: .runtimeOrUncertainFailure)
    }
}
