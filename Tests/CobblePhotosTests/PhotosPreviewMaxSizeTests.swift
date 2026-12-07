import AppKit
@testable import CobblePhotos
import CoreGraphics
import Foundation
import ImageIO
import SmithCore
import SmithTestSupport
import Testing

@Suite("Photos Preview Max Size Seam")
struct PhotosPreviewMaxSizeTests {
    @Test("S-12: --max-size 512 caps preview JPEG longest edge at 512 px while preserving PhotosFaceCropImage")
    func previewMaxSizeCapsLongestEdgeWithoutChangingFaceCrop() async throws {
        let largeImage = try Self.makeSolidImage(width: 1_600, height: 1_200)

        let cappedData = try #require(PhotoKitPreviewExporter.jpegData(largeImage, maxDimension: 512))
        let cappedSource = try #require(CGImageSourceCreateWithData(cappedData as CFData, nil))
        let cappedCG = try #require(CGImageSourceCreateImageAtIndex(cappedSource, 0, nil))
        #expect(max(cappedCG.width, cappedCG.height) == 512)
        #expect(min(cappedCG.width, cappedCG.height) == 384)

        let defaultData = try #require(PhotoKitPreviewExporter.jpegData(largeImage))
        let defaultSource = try #require(CGImageSourceCreateWithData(defaultData as CFData, nil))
        let defaultCG = try #require(CGImageSourceCreateImageAtIndex(defaultSource, 0, nil))
        #expect(max(defaultCG.width, defaultCG.height) == 1_600)

        let cropRect = PhotosFaceCropImage.cropRect(width: 400, height: 300, around: nil)
        #expect(cropRect == CGRect(x: 50, y: 0, width: 300, height: 300))

        let cobbleBinary = try await TestCLI.buildIfMissing()
        let exportHelp = try await TestProcess.run(
            executable: cobbleBinary,
            arguments: ["photos", "export", "--help"],
            standardInput: .nullDevice
        )
        #expect(exportHelp.exitCode == 0)
        #expect(exportHelp.stdout.contains("--max-size"))
    }

    private static func makeSolidImage(width: Int, height: Int) throws -> NSImage {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
    }
}
