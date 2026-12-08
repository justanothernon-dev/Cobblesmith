import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import SmithCore
import UniformTypeIdentifiers

enum SyntheticMediaGenerator {
    /// Serializes `AVAssetWriter` H.264 encodes to one active session at a time while coalescing
    /// repeated `cacheKey` requests so virtualized macOS CI runners never deadlock headless VideoToolbox.
    private actor MovieEncoder {
        static let shared = MovieEncoder()
        private var cache: [String: Data] = [:]
        private var busy = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func movieData(width: Int, height: Int, liveContentIdentifier: String?) async throws -> Data {
            let cacheKey = "\(width)x\(height):\(liveContentIdentifier ?? "")"
            if let cached = cache[cacheKey] { return cached }
            while busy {
                await withCheckedContinuation { waiters.append($0) }
            }
            busy = true
            defer {
                busy = false
                let pending = waiters
                waiters.removeAll()
                for waiter in pending { waiter.resume() }
            }
            if let cached = cache[cacheKey] { return cached }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("cobble-synth-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try await SyntheticMediaGenerator.encodeQuickTimeMovie(
                to: tempURL, width: width, height: height, liveContentIdentifier: liveContentIdentifier
            )
            let bytes = try Data(contentsOf: tempURL)
            cache[cacheKey] = bytes
            return bytes
        }
    }

    static func writeStillImage(
        to url: URL,
        type: UTType = .jpeg,
        width: Int = 64,
        height: Int = 48,
        exifTimestamp: String? = "2026:07:04 09:30:15",
        cameraModel: String? = "SyntheticCam X1",
        liveContentIdentifier: String? = nil
    ) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL, type.identifier as CFString, 1, nil
              ) ?? CGImageDestinationCreateWithURL(
                  url as CFURL, UTType.tiff.identifier as CFString, 1, nil
              ) else {
            throw SmithError(code: "image_gen_failed", message: "Could not create synthetic image at \(url.path).")
        }

        var properties: [CFString: Any] = [:]
        if let exifTimestamp {
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: exifTimestamp
            ]
        }
        if let cameraModel {
            properties[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFModel: cameraModel
            ]
        }
        if let liveContentIdentifier {
            properties[kCGImagePropertyMakerAppleDictionary] = [
                "17" as CFString: liveContentIdentifier
            ]
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw SmithError(code: "image_finalize_failed", message: "Failed finalizing image at \(url.path).")
        }
    }

    static func writeQuickTimeMovie(
        to url: URL,
        width: Int = 64,
        height: Int = 48,
        liveContentIdentifier: String? = nil
    ) async throws {
        let bytes = try await MovieEncoder.shared.movieData(
            width: width, height: height, liveContentIdentifier: liveContentIdentifier
        )
        try bytes.write(to: url, options: .atomic)
    }

    private static func encodeQuickTimeMovie(
        to url: URL, width: Int, height: Int, liveContentIdentifier: String?
    ) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        if let liveContentIdentifier {
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = "com.apple.quicktime.content.identifier" as NSString
            item.dataType = kCMMetadataBaseDataType_UTF8 as String
            item.value = liveContentIdentifier as NSString
            writer.metadata = [item]
        }

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw SmithError(code: "movie_start_failed", message: "Failed starting AVAssetWriter.")
        }
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        }
        if let pixelBuffer {
            _ = adaptor.append(pixelBuffer, withPresentationTime: .zero)
            _ = adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: 1, timescale: 2))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw SmithError(code: "movie_finish_failed", message: "Failed finishing synthetic .mov.")
        }
    }
}
