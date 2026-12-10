// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/SigLIP2.
import CoreGraphics
import Foundation

/// Matches the Hugging Face SigLIP image processor: PIL bilinear resize (antialiased when shrinking) to a square,
/// rescale to [0, 1], normalize per channel. Output is planar float32 `[3, size, size]`.
enum SigLIP2ImagePreprocessor {
    /// Where one separable pass reads and writes: `lines` rows (or columns) of RGBA samples.
    struct Pass {
        let lines: Int
        let inLength: Int
        let outLength: Int
        let sampleStride: Int
        let lineStride: Int
        let outSampleStride: Int
        let outLineStride: Int
        let outCount: Int
    }

    static func pixels(from image: CGImage, config: SigLIP2Config) throws -> [Float] {
        let width = image.width
        let height = image.height
        let size = config.imageSize
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else {
            throw SigLIP2Failure.invalidInput("could not decode a \(width)x\(height) image")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Horizontal pass, then vertical, each rounded to 8 bits like PIL. Layout stays 4 bytes per pixel.
        let horizontal = resample(rgba, Pass(
            lines: height, inLength: width, outLength: size, sampleStride: 4, lineStride: width * 4,
            outSampleStride: 4, outLineStride: size * 4, outCount: height * size * 4
        ))
        let resized = resample(horizontal, Pass(
            lines: size, inLength: height, outLength: size, sampleStride: size * 4, lineStride: 4,
            outSampleStride: size * 4, outLineStride: 4, outCount: size * size * 4
        ))
        var planar = [Float](repeating: 0, count: 3 * size * size)
        for channel in 0..<3 {
            let scale = 1 / (255 * config.imageStd[channel])
            let offset = config.imageMean[channel] / config.imageStd[channel]
            let base = channel * size * size
            for pixel in 0..<(size * size) {
                planar[base + pixel] = Float(resized[pixel * 4 + channel]) * scale - offset
            }
        }
        return planar
    }

    /// One separable pass of PIL's `ImagingResample` with the triangle filter, rounding to 8 bits like PIL.
    static func resample(_ input: [UInt8], _ pass: Pass) -> [UInt8] {
        let scale = Double(pass.inLength) / Double(pass.outLength)
        let filterScale = max(scale, 1)
        var starts = [Int](repeating: 0, count: pass.outLength)
        var counts = [Int](repeating: 0, count: pass.outLength)
        let taps = Int((filterScale * 2).rounded(.up)) + 2
        var weights = [Float](repeating: 0, count: pass.outLength * taps)
        for out in 0..<pass.outLength {
            let center = (Double(out) + 0.5) * scale
            let low = max(Int((center - filterScale + 0.5).rounded(.down)), 0)
            let high = min(Int((center + filterScale + 0.5).rounded(.down)), pass.inLength)
            var row = [Double](repeating: 0, count: high - low)
            for index in low..<high { row[index - low] = max(0, 1 - abs((Double(index) - center + 0.5) / filterScale)) }
            let total = row.reduce(0, +)
            for (offset, weight) in row.enumerated() {
                weights[out * taps + offset] = Float(total > 0 ? weight / total : 0)
            }
            starts[out] = low
            counts[out] = min(high - low, taps)
        }
        var output = [UInt8](repeating: 0, count: pass.outCount)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                weights.withUnsafeBufferPointer { weight in
                    for line in 0..<pass.lines {
                        let lineBase = line * pass.lineStride
                        let outBase = line * pass.outLineStride
                        for out in 0..<pass.outLength {
                            var red: Float = 0
                            var green: Float = 0
                            var blue: Float = 0
                            var index = lineBase + starts[out] * pass.sampleStride
                            let weightBase = out * taps
                            for tap in 0..<counts[out] {
                                let tapWeight = weight[weightBase + tap]
                                red += tapWeight * Float(source[index])
                                green += tapWeight * Float(source[index + 1])
                                blue += tapWeight * Float(source[index + 2])
                                index += pass.sampleStride
                            }
                            let target = outBase + out * pass.outSampleStride
                            destination[target] = UInt8(max(0, min(255, red.rounded())))
                            destination[target + 1] = UInt8(max(0, min(255, green.rounded())))
                            destination[target + 2] = UInt8(max(0, min(255, blue.rounded())))
                        }
                    }
                }
            }
        }
        return output
    }
}
