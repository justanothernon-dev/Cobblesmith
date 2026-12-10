// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/ClefVision/ClefImagePreprocessor.swift.
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import SmithCore

/// The Decision 3.0 vision tower's image shape and normalization, from `coreml_config.json`.
struct D3VisionGeometry: Sendable {
    let patchSize: Int
    let mergeSize: Int
    let temporalPatch: Int
    /// Width of the vision tower's own hidden state (not the text model's).
    let hidden: Int
    let headDim: Int
    /// The position table is `positionSide × positionSide`.
    let positionSide: Int
    let ropeTheta: Double
    let minPixels: Int
    /// Capped so every resized image fits the largest vision bucket instead of failing.
    let maxPixels: Int
    let mean: [Float]
    let std: [Float]
    let rescale: Float

    var patchDim: Int { 3 * temporalPatch * patchSize * patchSize }

    init(vision: D3ConfigReader, image: D3ConfigReader) throws {
        patchSize = try vision.int("patch_size")
        mergeSize = try vision.int("merge_size")
        temporalPatch = try vision.int("temporal_patch_size")
        hidden = try vision.int("hidden_size")
        headDim = try hidden / max(vision.int("num_heads"), 1)
        positionSide = Int(Double(try vision.int("num_position_embeddings")).squareRoot())
        ropeTheta = vision.double("rope_theta") ?? 10_000
        minPixels = (try? image.int("min_pixels")) ?? 65_536
        let largestBucket = D3BucketID.visionBuckets.compactMap(\.maxPatches).max() ?? 0
        maxPixels = min((try? image.int("max_pixels")) ?? 1_638_400, largestBucket * patchSize * patchSize)
        mean = image.floats("mean", fallback: [0.5, 0.5, 0.5])
        std = image.floats("std", fallback: [0.5, 0.5, 0.5])
        rescale = Float(image.double("rescale") ?? 1 / 255)
        guard mergeSize > 0, patchSize > 0, mean.count == 3, std.count == 3 else {
            throw D3Assets.invalid("coreml_config.json has a malformed vision section")
        }
    }
}

/// One image cut into vision patches: `rows` is `[count × patchDim]` in spatial-merge-block order.
struct D3ImagePatches: Sendable {
    let rows: [Float]
    let gridHeight: Int
    let gridWidth: Int

    var count: Int { gridHeight * gridWidth }
}

/// Qwen2-VL image preprocessing as transformers' `Qwen2VLImageProcessor` does it: smart-resize to multiples of
/// patch × merge within the pixel budget, antialiased bicubic resize, rescale and normalize, then patchify with
/// the single frame repeated along the temporal patch axis.
enum D3ImagePreprocessor {
    static func loadImage(at url: URL) throws -> CGImage {
        do {
            return try UprightImageLoader.decode(contentsOf: url)
        } catch {
            throw unreadable(url)
        }
    }

    private static func unreadable(_ url: URL) -> SmithError {
        SmithError(code: "image_unreadable", message: "Could not read an image at \(url.path).", exitCode: .usageError)
    }

    /// `smart_resize`: both sides multiples of `factor`, area within [minPixels, maxPixels], aspect ratio kept.
    static func smartResize(height: Int, width: Int, factor: Int, minPixels: Int, maxPixels: Int) -> (Int, Int) {
        func rounded(_ value: Double) -> Int { Int((value / Double(factor)).rounded(.toNearestOrEven)) * factor }
        var newHeight = max(factor, rounded(Double(height)))
        var newWidth = max(factor, rounded(Double(width)))
        if newHeight * newWidth > maxPixels {
            let beta = (Double(height * width) / Double(maxPixels)).squareRoot()
            newHeight = max(factor, Int((Double(height) / beta / Double(factor)).rounded(.down)) * factor)
            newWidth = max(factor, Int((Double(width) / beta / Double(factor)).rounded(.down)) * factor)
        } else if newHeight * newWidth < minPixels {
            let beta = (Double(minPixels) / Double(height * width)).squareRoot()
            newHeight = Int((Double(height) * beta / Double(factor)).rounded(.up)) * factor
            newWidth = Int((Double(width) * beta / Double(factor)).rounded(.up)) * factor
        }
        return (newHeight, newWidth)
    }

    static func patches(from image: CGImage, geometry: D3VisionGeometry) throws -> D3ImagePatches {
        let (targetHeight, targetWidth) = smartResize(
            height: image.height, width: image.width, factor: geometry.patchSize * geometry.mergeSize,
            minPixels: geometry.minPixels, maxPixels: geometry.maxPixels
        )
        let planar = try resizedPlanar(image, height: targetHeight, width: targetWidth)
        let gridHeight = targetHeight / geometry.patchSize
        let gridWidth = targetWidth / geometry.patchSize
        var rows = [Float](repeating: 0, count: gridHeight * gridWidth * geometry.patchDim)
        let scale = (0..<3).map { geometry.rescale / geometry.std[$0] }
        let offset = (0..<3).map { geometry.mean[$0] / geometry.std[$0] }
        let positions = mergeOrder(gridHeight: gridHeight, gridWidth: gridWidth, mergeSize: geometry.mergeSize)
        let patch = geometry.patchSize
        for (row, position) in positions.enumerated() {
            let base = row * geometry.patchDim
            for channel in 0..<3 {
                for frame in 0..<geometry.temporalPatch {
                    for patchRow in 0..<patch {
                        let source = channel * targetHeight * targetWidth
                            + (position.row * patch + patchRow) * targetWidth + position.column * patch
                        let destination = base + ((channel * geometry.temporalPatch + frame) * patch + patchRow) * patch
                        for patchColumn in 0..<patch {
                            rows[destination + patchColumn] =
                                planar[source + patchColumn] * scale[channel] - offset[channel]
                        }
                    }
                }
            }
        }
        return D3ImagePatches(rows: rows, gridHeight: gridHeight, gridWidth: gridWidth)
    }

    /// Patch grid positions in spatial-merge-block order: block row, block column, then row and column inside it.
    static func mergeOrder(gridHeight: Int, gridWidth: Int, mergeSize: Int) -> [(row: Int, column: Int)] {
        var order: [(row: Int, column: Int)] = []
        order.reserveCapacity(gridHeight * gridWidth)
        for blockRow in 0..<(gridHeight / mergeSize) {
            for blockColumn in 0..<(gridWidth / mergeSize) {
                for innerRow in 0..<mergeSize {
                    for innerColumn in 0..<mergeSize {
                        order.append((blockRow * mergeSize + innerRow, blockColumn * mergeSize + innerColumn))
                    }
                }
            }
        }
        return order
    }

    /// Decodes to RGB without colour management and resizes with torchvision's antialiased bicubic, rounding to
    /// 8 bits after each separable pass like torch's uint8 path. Returns planar `[3][height][width]` in 0...255.
    static func resizedPlanar(_ image: CGImage, height: Int, width: Int) throws -> [Float] {
        let sourceWidth = image.width
        let sourceHeight = image.height
        let rgba = try rawRGBA(image)
        let plane = sourceHeight * sourceWidth
        var planar = [Float](repeating: 0, count: 3 * plane)
        for pixel in 0..<plane {
            for channel in 0..<3 { planar[channel * plane + pixel] = Float(rgba[pixel * 4 + channel]) }
        }
        if sourceHeight == height, sourceWidth == width { return planar }
        func toByte(_ value: Float) -> Float { min(255, max(0, (value + 0.5).rounded(.down))) }
        let horizontal = resample(
            planar, lines: sourceHeight, inLength: sourceWidth, outLength: width, alongWidth: true
        ).map(toByte)
        return resample(
            horizontal, lines: width, inLength: sourceHeight, outLength: height, alongWidth: false
        ).map(toByte)
    }

    /// Interleaved RGBA8 with straight alpha in device RGB, so an embedded colour profile is not applied.
    static func rawRGBA(_ image: CGImage) throws -> [UInt8] {
        var format = vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passRetained(CGColorSpaceCreateDeviceRGB()),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), version: 0, decode: nil,
            renderingIntent: .defaultIntent
        )
        defer { format.colorSpace.release() }
        var buffer = vImage_Buffer()
        let source = image.copy(colorSpace: CGColorSpaceCreateDeviceRGB()) ?? image
        let status = vImageBuffer_InitWithCGImage(&buffer, &format, nil, source, vImage_Flags(kvImageNoFlags))
        guard status == kvImageNoError, let base = buffer.data else {
            throw SmithError(
                code: "image_unreadable",
                message: "Could not decode a \(image.width) × \(image.height) image (vImage \(status)).",
                exitCode: .usageError
            )
        }
        defer { free(base) }
        let rowBytes = image.width * 4
        var rgba = [UInt8](repeating: 0, count: image.height * rowBytes)
        rgba.withUnsafeMutableBytes { destination in
            for line in 0..<image.height {
                let start = destination.baseAddress?.advanced(by: line * rowBytes)
                start?.copyMemory(from: base.advanced(by: line * buffer.rowBytes), byteCount: rowBytes)
            }
        }
        return rgba
    }

    /// One separable bicubic pass over three channels. Along the width the input is `[c][lines][inLength]` and
    /// the output `[c][lines][outLength]`; otherwise the input is `[c][inLength][lines]` and the output
    /// `[c][outLength][lines]`.
    static func resample(_ input: [Float], lines: Int, inLength: Int, outLength: Int, alongWidth: Bool) -> [Float] {
        let taps = bicubicTaps(inLength: inLength, outLength: outLength)
        var output = [Float](repeating: 0, count: 3 * lines * outLength)
        for channel in 0..<3 {
            for line in 0..<lines {
                for out in 0..<outLength {
                    var sum: Float = 0
                    if alongWidth {
                        let base = channel * lines * inLength + line * inLength
                        for (index, weight) in taps[out] { sum += input[base + index] * weight }
                        output[channel * lines * outLength + line * outLength + out] = sum
                    } else {
                        let base = channel * inLength * lines
                        for (index, weight) in taps[out] { sum += input[base + index * lines + line] * weight }
                        output[channel * outLength * lines + out * lines + line] = sum
                    }
                }
            }
        }
        return output
    }

    /// Normalized bicubic (Keys, a = -0.5) taps per output index, with support widened when shrinking.
    static func bicubicTaps(inLength: Int, outLength: Int) -> [[(Int, Float)]] {
        let scale = Double(inLength) / Double(outLength)
        let support = 2.0 * max(scale, 1)
        let inverse = 1 / max(scale, 1)
        func cubic(_ value: Double) -> Double {
            let coefficient = -0.5
            let distance = abs(value)
            if distance < 1 { return ((coefficient + 2) * distance - (coefficient + 3)) * distance * distance + 1 }
            if distance < 2 { return (((distance - 5) * distance + 8) * distance - 4) * coefficient }
            return 0
        }
        return (0..<outLength).map { out in
            let center = (Double(out) + 0.5) * scale
            let low = max(Int((center - support + 0.5).rounded(.down)), 0)
            let high = min(Int((center + support + 0.5).rounded(.down)), inLength)
            let weights = (low..<high).map { cubic((Double($0) - center + 0.5) * inverse) }
            let total = weights.reduce(0, +)
            return (low..<high).enumerated().map { ($0.element, Float(total != 0 ? weights[$0.offset] / total : 0)) }
        }
    }
}

extension UprightImageLoader {
    static func decode(contentsOf url: URL) throws -> CGImage {
        try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// Orientations 5 through 8 swap the axes when ImageIO decodes an upright thumbnail.
    static func orientedPixelSize(at url: URL) throws -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
            throw SmithError(code: "image_unreadable", message: "Could not read image dimensions.",
                             exitCode: .usageError)
        }
        return (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            ? (height, width) : (width, height)
    }
}
