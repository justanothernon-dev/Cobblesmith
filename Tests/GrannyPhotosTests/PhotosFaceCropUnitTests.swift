import CoreGraphics
import Foundation
import GrannyCore
@testable import GrannyPhotos
import ImageIO
import Testing
import UniformTypeIdentifiers

@Suite("Face crop image processing and local selection")
struct PhotosFaceCropUnitTests {
    @Test("Difference hash uses all 64 bits and accepts up to six differences")
    func differenceHash() throws {
        let ascending = try gradient()
        let descending = try gradient(reversed: true)
        #expect(try PhotosFaceCropImage.differenceHash(ascending) == UInt64.max)
        #expect(try PhotosFaceCropImage.differenceHash(descending) == 0)
        #expect(PhotosFaceCropImage.isDuplicate(0, of: 0b111111))
        #expect(!PhotosFaceCropImage.isDuplicate(0, of: 0b1111111))
    }

    @Test("Padded squares slide inside both edges of a rectangular image")
    func cropPaddingAndClamping() {
        let topLeft = PhotoBoundingBox(originX: 0, originY: 0, width: 0.1, height: 0.1)
        let bottomRight = PhotoBoundingBox(originX: 0.9, originY: 0.9, width: 0.1, height: 0.1)
        #expect(PhotosFaceCropImage.cropRect(width: 400, height: 300, around: topLeft)
                == CGRect(x: 0, y: 0, width: 80, height: 80))
        #expect(PhotosFaceCropImage.cropRect(width: 400, height: 300, around: bottomRight)
                == CGRect(x: 320, y: 220, width: 80, height: 80))
        #expect(PhotosFaceCropImage.cropRect(width: 400, height: 300, around: nil)
                == CGRect(x: 50, y: 0, width: 300, height: 300))
    }

    @Test("Decoding applies the preview JPEG's EXIF orientation")
    func previewOrientation() throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data, UTType.jpeg.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, try gradient(), [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let image = try PhotosFaceCropImage.decode(data as Data)
        #expect(image.width == 8)
        #expect(image.height == 9)
    }

    @Test("Local crop export skips iCloud-only and degraded thumbnail previews and warns when still short")
    func partialLocalExport() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-partial")
        defer { try? FileManager.default.removeItem(at: root) }
        let person = PhotoPersonInfo(id: "CLUSTER", displayName: "", assetCount: 4, isNamed: false)
        let engine = try FixturePhotosLibraryEngine(previewResultByID: [
            "CLOUD": .init(jpegData: Data(), degraded: false, downloadedFromCloud: true),
            "THUMBNAIL": .init(jpegData: PhotosFaceCropImage.jpeg(gradient(reversed: true)), degraded: true),
            "SHARP": .init(jpegData: PhotosFaceCropImage.jpeg(gradient()), degraded: false)
        ])
        let candidates = ["CLOUD", "THUMBNAIL", "SHARP", "GROUP-DUPLICATE"].map { id in
            PhotosFaceCropCandidate(assetID: id, faceBox: nil, bodyBox: nil, captureDate: nil, duplicateGroup: 1)
        }
        let request = PhotosPeopleCropExportRequest(samples: 3, outputPath: root.path, cropSize: 64)
        let directory = try PhotosPathSafety.validatedOutputDirectory(
            request.outputPath, homeDirectory: root, systemLibrary: root.appendingPathComponent("System.photoslibrary")
        )
        let result = try await PhotosFaceCropExporter(engine: engine, request: request)
            .run([.init(person: person, candidates: candidates)], in: directory)
        let exported = try #require(result.people.first)
        #expect(exported.exportedCrops?.map(\.assetId) == ["SHARP"])
        #expect(exported.skippedDuplicates == 1)
        #expect(exported.exportedCrops?.first?.degraded == false)
        let warning = try #require(result.warnings.first)
        #expect(result.warnings.count == 1)
        #expect(warning.contains("CLUSTER"))
        #expect(warning.contains("1 of 3"))
        #expect(warning.contains("local"))
        #expect(warning.contains("--download"))
    }

    @Test("Crop export skips missing or timed-out candidates and rejects crop-only CLI flags without --export-crops")
    func skipsMissingCandidateAndRejectsOrphanCropFlags() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-skip-err")
        defer { try? FileManager.default.removeItem(at: root) }
        let person = PhotoPersonInfo(id: "CLUSTER-ERR", displayName: "", assetCount: 2, isNamed: false)
        let engine = try FixturePhotosLibraryEngine(previewResultByID: [
            "GOOD": .init(jpegData: PhotosFaceCropImage.jpeg(gradient()), degraded: false)
        ])
        engine.simulatedErrorByAssetID["MISSING"] = GrannyError(
            code: "not_found", message: "Not found in PhotoKit.", exitCode: .notFound
        )
        let candidates = ["MISSING", "GOOD"].map {
            PhotosFaceCropCandidate(assetID: $0, faceBox: nil, bodyBox: nil, captureDate: nil, duplicateGroup: nil)
        }
        let request = PhotosPeopleCropExportRequest(samples: 1, outputPath: root.path, cropSize: 64)
        let directory = try PhotosPathSafety.validatedOutputDirectory(
            request.outputPath, homeDirectory: root, systemLibrary: root.appendingPathComponent("System.photoslibrary")
        )
        let result = try await PhotosFaceCropExporter(engine: engine, request: request)
            .run([.init(person: person, candidates: candidates)], in: directory)
        #expect(result.people.first?.exportedCrops?.map(\.assetId) == ["GOOD"])

        for extra in [["--crop-size", "5000"], ["--include-context"], ["--download"]] {
            let run = try PhotosCLITestHelper.run(["photos", "people", "--direct"] + extra)
            #expect(run.exitCode == 2)
            let err = try PhotosCLITestHelper.parseJSON(run.stdout)["error"] as? [String: Any]
            #expect(err?["code"] as? String == "invalid_query")
        }
    }

    private func gradient(reversed: Bool = false) throws -> CGImage {
        let gray = try #require(CGContext(
            data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        for column in 0..<9 {
            let shade = CGFloat(reversed ? 8 - column : column) / 8
            gray.setFillColor(gray: shade, alpha: 1)
            gray.fill(CGRect(x: column, y: 0, width: 1, height: 8))
        }
        return try #require(gray.makeImage())
    }
}
