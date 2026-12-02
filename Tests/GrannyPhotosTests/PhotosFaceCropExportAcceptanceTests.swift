import CoreGraphics
import Foundation
import GrannyCore
import GrannyPhotos
import ImageIO
import SQLite3
import Testing
import UniformTypeIdentifiers

extension GrannyPhotosSuite.PhotosFaceCropExportAcceptanceTests {
    @Test("People --export-crops enforces permissions, System Library boundary, path safety, crop geometry, and 0600")
    func cropExportGuardsGeometryPermissionsAndOverwrite() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-guards")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root)
        let outDir = root.appendingPathComponent("crops-out", isDirectory: true)

        let denied = CropExportFixture.makeService(
            config: fixture.config, engine: FixturePhotosLibraryEngine(authStatus: .denied)
        )
        await CropExportFixture.expectErrorCode("photos_permission_required") {
            _ = try await denied.exportPeopleCrops(PhotosPeopleCropExportRequest(
                includeUnnamed: true, outputPath: outDir.path
            ))
        }

        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)
        await CropExportFixture.assertGuardRejections(service: service, fixture: fixture, outDir: outDir)

        let exported = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 1, outputPath: outDir.path, cropSize: 128, includeContext: true
        ))
        let cluster = try #require(exported.results.first { $0.id == CropExportFixture.clusterID })
        let crop = try #require(cluster.exportedCrops?.first)
        #expect(crop.assetId == CropExportFixture.assetDup1ID)
        #expect(crop.faceBox != nil)
        #expect(crop.downloadedFromCloud == false)
        let contextPath = try #require(crop.contextPath)
        #expect(FileManager.default.fileExists(atPath: contextPath))
        try CropExportFixture.assertJPEG(at: crop.cropPath, expectedSize: 128)
        try CropExportFixture.assertMode0600(crop.cropPath)
        try CropExportFixture.assertMode0600(contextPath)

        await CropExportFixture.expectErrorCode("destination_exists") {
            _ = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
                includeUnnamed: true, samples: 1, outputPath: outDir.path, cropSize: 128, overwrite: false
            ))
        }
        let overwritten = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 1, outputPath: outDir.path, cropSize: 128, overwrite: true
        ))
        #expect(overwritten.results.first?.exportedCrops?.count == 1)

        let cliBadSize = try PhotosCLITestHelper.run([
            "photos", "people", "--include-unnamed", "--export-crops", outDir.path, "--crop-size", "16", "--direct"
        ])
        #expect(cliBadSize.exitCode == 2)
        let errJSON = try PhotosCLITestHelper.parseJSON(cliBadSize.stdout)
        #expect((errJSON["error"] as? [String: Any])?["code"] as? String == "invalid_query")
    }

    @Test("People --export-crops collapses visually identical JPEGs via dHash and respects local-only vs --download")
    func cropExportVisualDHashDedupAndDownloadPolicy() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-dhash")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root)
        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)

        let localDir = root.appendingPathComponent("crops-local", isDirectory: true)
        let localOut = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 2, outputPath: localDir.path, download: false
        ))
        let localCluster = try #require(localOut.results.first { $0.id == CropExportFixture.clusterID })
        let localCrops = try #require(localCluster.exportedCrops)
        #expect(localCrops.map(\.assetId) == [CropExportFixture.assetDup1ID, CropExportFixture.assetDistinctLocalID])
        #expect((localCluster.skippedDuplicates ?? 0) >= 1)
        #expect(localCrops.allSatisfy { $0.downloadedFromCloud == false })

        let cloudDir = root.appendingPathComponent("crops-cloud", isDirectory: true)
        let cloudOut = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 2, outputPath: cloudDir.path, download: true
        ))
        let cloudCluster = try #require(cloudOut.results.first { $0.id == CropExportFixture.clusterID })
        let cloudCrops = try #require(cloudCluster.exportedCrops)
        #expect(cloudCrops.map(\.assetId) == [CropExportFixture.assetDup1ID, CropExportFixture.assetCloudID])
        #expect(cloudCrops[1].downloadedFromCloud == true)
        #expect(cloudCrops.allSatisfy { !$0.degraded })
        #expect(cloudOut.meta.warnings.isEmpty)
    }
}

extension GrannyPhotosSuite.PhotosFaceCropExportAcceptanceTests {
    @Test("People --export-crops skips degraded thumbnails offline and recommends --download when short")
    func cropExportSkipsDegradedThumbnailsOffline() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-degraded")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root, degradedIDs: [CropExportFixture.assetDup1ID])
        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)
        let output = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 3, outputPath: root.appendingPathComponent("crops").path
        ))
        let crops = try #require(output.results.first?.exportedCrops)
        #expect(crops.map(\.assetId) == [CropExportFixture.assetDup2ID, CropExportFixture.assetDistinctLocalID])
        #expect(crops.allSatisfy { !$0.degraded })
        #expect(output.meta.warnings.count == 1)
        #expect(output.meta.warnings.first?.contains("2 of 3") == true)
        #expect(output.meta.warnings.first?.contains("--download") == true)
    }

    @Test("People --export-crops and get keep stored boxes display-oriented for every EXIF orientation",
          arguments: 1...8)
    func cropExportFaceBoxIgnoresOrientation(_ orientation: Int) async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-orientation")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root)
        try CropExportFixture.exec(fixture.systemLib, """
            UPDATE ZASSET SET ZORIENTATION = \(orientation);
            UPDATE ZDETECTEDFACE SET ZCENTERX = 0.3, ZCENTERY = 0.6,
              ZBODYCENTERX = 0.3, ZBODYCENTERY = 0.6, ZBODYWIDTH = 0.2, ZBODYHEIGHT = 0.1;
            """)
        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)
        let output = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 1, outputPath: root.appendingPathComponent("crops").path
        ))
        let crop = try #require(output.results.first?.exportedCrops?.first)
        let detail = try service.get(id: crop.assetId, libraryPath: fixture.systemLib.path)
        let detection = try #require(detail.results.first?.persons.first)
        let face = try #require(crop.faceBox)
        let body = try #require(detection.bodyBox)
        #expect(detection.faceBox == face)
        for box in [face, body] {
            #expect(abs(box.originX + box.width / 2 - 0.3) < 1e-9)
            #expect(abs(box.originY + box.height / 2 - 0.4) < 1e-9)
        }
        #expect(abs(face.width - 0.4) < 1e-9)
        #expect(abs(face.height - 160.0 / 300.0) < 1e-9)
        #expect(abs(body.width - 0.2) < 1e-9)
        #expect(abs(body.height - 0.1) < 1e-9)
    }

    @Test("People --export-crops ranks local full-size images ahead of offloaded screenshots and tiny faces")
    func cropExportRanksLocalClearFacesFirst() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-ranking")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root)
        try CropExportFixture.exec(fixture.systemLib, """
            ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDWIDTH INTEGER;
            ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDHEIGHT INTEGER;
            INSERT INTO ZINTERNALRESOURCE
                (ZASSET, ZRESOURCETYPE, ZLOCALAVAILABILITY, ZUNORIENTEDWIDTH, ZUNORIENTEDHEIGHT) VALUES
                (4, 0, 1, 2048, 1536), (1, 14, 1, 2048, 1536);
            UPDATE ZASSET SET ZKINDSUBTYPE = 10 WHERE Z_PK = 1;
            """)
        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)
        let output = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
            includeUnnamed: true, samples: 2, outputPath: root.appendingPathComponent("crops").path
        ))
        #expect(output.results.first?.exportedCrops?.map(\.assetId) == [
            CropExportFixture.assetDistinctLocalID, CropExportFixture.assetDup2ID
        ])
    }

    @Test("People --export-crops --unnamed-only exports Face Clusters only and rejects --include-unnamed")
    func cropExportUnnamedOnly() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-crop-unnamed-only")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try CropExportFixture.makeLibraries(in: root)
        let namedID = "E1000000-0000-0000-0000-000000000002"
        try CropExportFixture.exec(fixture.systemLib, """
            INSERT INTO ZPERSON (
                Z_PK, ZPERSONUUID, ZFULLNAME, ZDISPLAYNAME, ZTYPE, ZMANUALORDER, ZDETECTIONTYPE, ZVERIFIEDTYPE
            ) VALUES (2, '\(namedID)', 'Named Subject', 'Named Subject', 0, 2, 1, 1);
            INSERT INTO ZDETECTEDFACE (
                Z_PK, ZUUID, ZASSETFORFACE, ZPERSONFORFACE, ZCENTERX, ZCENTERY, ZSIZE,
                ZSOURCEWIDTH, ZSOURCEHEIGHT, ZDETECTIONTYPE, ZQUALITY
            ) VALUES (9, 'CF-9', 4, 2, 0.2, 0.2, 0.3, 400, 300, 1, 0.9);
            """)
        let service = CropExportFixture.makeService(config: fixture.config, engine: fixture.engine)
        func export(_ folder: String, includeUnnamed: Bool, unnamedOnly: Bool) async throws -> [PhotoPersonInfo] {
            try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
                includeUnnamed: includeUnnamed, unnamedOnly: unnamedOnly, samples: 1,
                outputPath: root.appendingPathComponent(folder).path
            )).results
        }
        let both = try await export("both", includeUnnamed: true, unnamedOnly: false)
        #expect(Set(both.map(\.id)) == Set([CropExportFixture.clusterID, namedID]))
        let unnamed = try await export("unnamed", includeUnnamed: false, unnamedOnly: true)
        #expect(unnamed.map(\.id) == [CropExportFixture.clusterID])
        #expect(unnamed.first?.isNamed == false)
        #expect(unnamed.first?.exportedCrops?.count == 1)
        await CropExportFixture.expectErrorCode("usage_error") {
            _ = try await export("conflict", includeUnnamed: true, unnamedOnly: true)
        }
    }
}

private enum CropExportFixture {
    struct Fixture {
        let systemLib: URL
        let backupLib: URL
        let config: PhotosDiscoveryConfig
        let engine: FixturePhotosLibraryEngine
    }

    static let clusterID = "E1000000-0000-0000-0000-000000000001"
    static let assetDup1ID = "E2000000-0000-0000-0000-000000000001"
    static let assetDup2ID = "E2000000-0000-0000-0000-000000000002"
    static let assetCloudID = "E2000000-0000-0000-0000-000000000003"
    static let assetDistinctLocalID = "E2000000-0000-0000-0000-000000000004"

    static func exec(_ bundle: URL, _ sql: String) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, sql)
    }

    static func makeLibraries(in root: URL, degradedIDs: Set<String> = []) throws -> Fixture {
        let pictures = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let systemLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: pictures, name: "Photos Library.photoslibrary"
        )
        let backupLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Backup.photoslibrary")
        try seedCluster(in: systemLib)

        let gradientA = try makePatternJPEG(style: .horizontalGradient)
        let checkerboardB = try makePatternJPEG(style: .checkerboard)
        let verticalStripesC = try makePatternJPEG(style: .verticalBars)
        let assetRecords = [assetDup1ID, assetDup2ID, assetCloudID, assetDistinctLocalID].map {
            PhotoEngineAssetRecord(id: $0)
        }
        let engine = FixturePhotosLibraryEngine(
            assets: assetRecords,
            previewResultByID: [
                assetDup1ID: PhotoPreviewRenderResult(
                    jpegData: gradientA, degraded: degradedIDs.contains(assetDup1ID)
                ),
                assetDup2ID: PhotoPreviewRenderResult(jpegData: gradientA, degraded: false),
                assetCloudID: PhotoPreviewRenderResult(
                    jpegData: checkerboardB, degraded: false, downloadedFromCloud: true
                ),
                assetDistinctLocalID: PhotoPreviewRenderResult(jpegData: verticalStripesC, degraded: false)
            ]
        )
        let config = PhotosDiscoveryConfig(homeDirectory: root, spotlightLibraryPaths: [])
        return Fixture(systemLib: systemLib, backupLib: backupLib, config: config, engine: engine)
    }

    struct CropSeed {
        let rowKey: Int
        let uuid: String
        let filename: String
        let created: Double
        let faceSize: Double
        let quality: Double
    }

    private static func seedCluster(in bundle: URL) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
            INSERT INTO ZPERSON (
                Z_PK, ZPERSONUUID, ZFULLNAME, ZDISPLAYNAME, ZTYPE, ZMANUALORDER, ZDETECTIONTYPE, ZVERIFIEDTYPE
            ) VALUES (1, '\(clusterID)', '', '', 0, 1, 1, 2);
            """)
        let assets: [CropSeed] = [
            CropSeed(rowKey: 1, uuid: assetDup1ID, filename: "COPY_A.JPG",
                     created: 786_900_100, faceSize: 0.40, quality: 0.95),
            CropSeed(rowKey: 2, uuid: assetDup2ID, filename: "RESAVED_B.JPG",
                     created: 786_900_900, faceSize: 0.38, quality: 0.94),
            CropSeed(rowKey: 3, uuid: assetCloudID, filename: "CLOUD_C.JPG",
                     created: 786_900_500, faceSize: 0.35, quality: 0.92),
            CropSeed(rowKey: 4, uuid: assetDistinctLocalID, filename: "DISTINCT_D.JPG",
                     created: 786_900_700, faceSize: 0.30, quality: 0.90)
        ]
        for seed in assets {
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: seed.rowKey, uuid: seed.uuid, filename: seed.filename, originalFilename: seed.filename,
                width: 400, height: 300, dateCreated: seed.created
            ))
            try PhotosSQLiteTestBuilder.exec(handle, """
                INSERT INTO ZDETECTEDFACE (
                    Z_PK, ZUUID, ZASSETFORFACE, ZPERSONFORFACE, ZCENTERX, ZCENTERY, ZSIZE,
                    ZSOURCEWIDTH, ZSOURCEHEIGHT, ZDETECTIONTYPE, ZQUALITY
                ) VALUES (\(seed.rowKey), 'CF-\(seed.rowKey)', \(seed.rowKey), 1, 0.5, 0.5,
                          \(seed.faceSize), 400, 300, 1, \(seed.quality));
                """)
        }
    }

    enum PatternStyle { case horizontalGradient, checkerboard, verticalBars }

    static func makePatternJPEG(style: PatternStyle) throws -> Data {
        let width = 400
        let height = 300
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            throw GrannyError(code: "img_error", message: "Could not allocate CGContext.")
        }
        for row in 0..<8 {
            for col in 0..<8 {
                let gray: CGFloat = switch style {
                case .horizontalGradient: CGFloat(col) / 7.0
                case .checkerboard: (row + col).isMultiple(of: 2) ? 0.95 : 0.05
                case .verticalBars: col.isMultiple(of: 2) ? 0.90 : 0.10
                }
                ctx.setFillColor(red: gray, green: gray, blue: gray, alpha: 1.0)
                ctx.fill(CGRect(x: col * 50, y: row * 38, width: 50, height: 38))
            }
        }
        guard let image = ctx.makeImage() else {
            throw GrannyError(code: "img_error", message: "Could not create CGImage.")
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw GrannyError(code: "img_error", message: "Could not create JPEG destination.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw GrannyError(code: "img_error", message: "Could not finalize JPEG.")
        }
        return data as Data
    }

    static func assertJPEG(at path: String, expectedSize: Int) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            Issue.record("Expected valid JPEG at \(path)")
            return
        }
        #expect(image.width == expectedSize)
        #expect(image.height == expectedSize)
    }

    static func assertMode0600(_ path: String) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }

    static func expectErrorCode(_ code: String, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected GrannyError(\(code))")
        } catch let error as GrannyError {
            #expect(error.code == code)
        } catch {
            Issue.record("Expected GrannyError(\(code)), got \(error)")
        }
    }

    static func assertGuardRejections(service: PhotosService, fixture: Fixture, outDir: URL) async {
        await expectErrorCode("non_system_library_unsupported") {
            _ = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
                libraryPath: fixture.backupLib.path, includeUnnamed: true, outputPath: outDir.path
            ))
        }
        await expectErrorCode("protected_output_path") {
            _ = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
                includeUnnamed: true, outputPath: fixture.systemLib.appendingPathComponent("originals").path
            ))
        }
        await expectErrorCode("invalid_query") {
            _ = try await service.exportPeopleCrops(PhotosPeopleCropExportRequest(
                includeUnnamed: true, outputPath: outDir.path, cropSize: 16
            ))
        }
    }

    static func makeService(config: PhotosDiscoveryConfig, engine: any PhotosLibraryEngine) -> PhotosService {
        PhotosService(
            discoveryConfig: config,
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0),
            libraryEngine: engine
        )
    }
}
