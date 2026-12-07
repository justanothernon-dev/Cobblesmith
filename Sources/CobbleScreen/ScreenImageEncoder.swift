import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ScreenImageFormat {
    var uniformType: UTType { self == .jpeg ? .jpeg : .png }
}

enum ScreenImageEncoder {
    static func capped(_ image: CGImage, maxDimension: Int) throws -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > maxDimension else { return image }
        let scale = Double(maxDimension) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScreenErrorTranslator.captureFailed
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let result = context.makeImage() else { throw ScreenErrorTranslator.captureFailed }
        return result
    }

    static func encode(_ image: CGImage, format: ScreenImageFormat) throws -> Data {
        let data = NSMutableData()
        let type = format.uniformType
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ScreenErrorTranslator.captureFailed
        }
        let properties: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: 0.85] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ScreenErrorTranslator.captureFailed }
        return data as Data
    }
}
