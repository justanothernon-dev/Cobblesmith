import AppKit
import ImageIO
import Foundation
import GrannyCore
@testable import GrannyPhotos
import SQLite3
import Testing

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func strictCoordinates() throws {
        #expect(throws: GrannyError.self) { try PhotosGeoFilter(near: "10,bad,20", radiusKm: 1) }
        let root = try Stage2WritesSupport.makeTempDir(prefix: "coordinate")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let points = try PhotosSQLiteStore.read(library: library) {
            try $0.rows("SELECT 0 AS ZLATITUDE, -180 AS ZLONGITUDE", map: PhotosModelConstants.coordinate)
        }
        #expect(points.first?.flatMap { $0.longitude } == -180)
    }

    @Test func corruptSibling() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "discovery")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let bad = library.deletingLastPathComponent().appendingPathComponent("Archive.photoslibrary/database")
        try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try Data("corrupt".utf8).write(to: bad.appendingPathComponent("Photos.sqlite"))
        let results = try PhotosLibraryDiscovery(config: config).discover(searchRoots: [])
        #expect(results.count == 2)
        #expect(results.first { $0.isSystemLibrary }?.modelVersion != nil)
        #expect(results.first { !$0.isSystemLibrary }?.modelVersion == nil)
    }

    private func asset(_ id: String, _ filename: String) -> PhotoEngineAssetRecord {
        PhotoEngineAssetRecord(id: id, resources: [
            PhotoEngineResourceDescriptor(resourceId: "photo", role: "photo", filename: filename, uti: "public.jpeg")
        ])
    }

    @Test func collisionIncludesFallback() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "collision")
        defer { try? FileManager.default.removeItem(at: root) }
        let assets = [asset("A", "C_frame.jpg"), asset("B", "frame.jpg"), asset("C", "frame.jpg")]
        let coordinator = PhotosExportCoordinator(engine: FixturePhotosLibraryEngine(assets: assets),
            request: PhotosExportRequest(ids: assets.map(\.id), outputPath: root.path),
            directory: PhotosPathSafety.resolvingExistingPrefix(root))
        let (receipts, _) = try await coordinator.run(assets: assets)
        #expect(Set(receipts.flatMap(\.files).map(\.path)).count == 3)
    }

    @Test func latePublicationFailureRestoresBatch() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("existing.jpg")
        let bytes = Data("previous contents".utf8)
        try bytes.write(to: original)
        // The last resource stages normally and fails the filesystem's name limit at publication.
        let assets = [asset("A", "new.jpg"), asset("B", "existing.jpg"),
                      asset("C", String(repeating: "x", count: 300))]
        let coordinator = PhotosExportCoordinator(engine: FixturePhotosLibraryEngine(assets: assets),
            request: PhotosExportRequest(ids: assets.map(\.id), outputPath: root.path, overwrite: true),
            directory: PhotosPathSafety.resolvingExistingPrefix(root))
        await #expect(throws: GrannyError.self) { try await coordinator.run(assets: assets) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["existing.jpg"])
        #expect(try Data(contentsOf: original) == bytes)
    }

    @Test func primaryAloneCannotSuppressPair() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "companions")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let inputs = try await Stage2WritesSupport.seedIncomingAndExistingDuplicates(root: root, sysLib: library)
        let groups = try await PhotosInputPairGrouper.units(paths: inputs.passedPaths, noPair: false)
        let pairs = groups.filter { $0.input.resources.count == 2 }
        #expect(pairs.count == 2)
        let database = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(database) }
        try PhotosSQLiteTestBuilder.exec(database, """
            ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDWIDTH INTEGER DEFAULT 0;
            ALTER TABLE ZINTERNALRESOURCE ADD COLUMN ZUNORIENTEDHEIGHT INTEGER DEFAULT 0;
            ALTER TABLE ZASSET ADD COLUMN ZVIDEOCPDURATIONVALUE INTEGER DEFAULT 0;
            ALTER TABLE ZADDITIONALASSETATTRIBUTES ADD COLUMN ZVIDEOCPDURATIONTIMESCALE INTEGER DEFAULT 0;
            """)
        for (index, pair) in pairs.enumerated() {
            let primary = pair.primary
            let filename = "primary-\(index).jpg"
            let original = library.appendingPathComponent("originals/0/" + filename)
            try FileManager.default.copyItem(at: primary.url, to: original)
            try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: 10 + index, uuid: "PAIR-\(index)", filename: filename,
                originalFilename: filename, originalFileSize: Int64(primary.size)
            ))
        }
        for (index, pair) in pairs.enumerated() {
            let alternate = try #require(pair.alternate)
            let stray = library.appendingPathComponent("originals/0/primary-\(index)." + alternate.url.pathExtension)
            try FileManager.default.copyItem(at: alternate.url, to: stray)
            #expect(try PhotosImportDeduplicator.matches([pair], library: library).isEmpty)
            try FileManager.default.removeItem(at: stray)
            try checkCompanion(pair, index: index, library: library, database: database)
        }
    }

    private func checkCompanion(_ pair: PhotosImportUnit, index: Int, library: URL, database: OpaquePointer) throws {
        let alternate = try #require(pair.alternate)
        let motion = alternate.kind == .movie
        let key = 10 + index
        let subtype = motion ? 18 : 17
        let uti = motion ? 23 : 9
        try PhotosSQLiteTestBuilder.exec(database, """
            INSERT INTO ZINTERNALRESOURCE (ZASSET, ZDATASTORESUBTYPE, ZCOMPACTUTI, ZDATALENGTH, ZLOCALAVAILABILITY)
            VALUES (\(key), \(subtype), '\(uti)', \(alternate.size), 1)
            """)
        if motion {
            try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZASSET SET ZKINDSUBTYPE = 2 WHERE Z_PK = \(key)")
        }
        func match() throws -> PhotoDuplicateMatchKind? {
            try PhotosImportDeduplicator.matches([pair], library: library)[pair.primary.url]?.kind
        }
        #expect(try match() == nil)
        let suffix = motion ? "_3.mov" : "_4." + alternate.url.pathExtension
        let stored = library.appendingPathComponent("originals/0/primary-\(index)" + suffix)
        var bytes = try Data(contentsOf: alternate.url)
        try bytes.write(to: stored)
        #expect(try match() == .sha256)
        bytes[0] ^= 1
        try bytes.write(to: stored)
        #expect(try match() == nil)
        try FileManager.default.removeItem(at: stored)
        try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZINTERNALRESOURCE SET ZLOCALAVAILABILITY = 0")
        #expect(try match() == .metadata)
        try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZINTERNALRESOURCE SET ZUNORIENTEDWIDTH = 1")
        #expect(try match() == nil)
        try PhotosSQLiteTestBuilder.exec(database, """
            UPDATE ZINTERNALRESOURCE SET ZUNORIENTEDWIDTH = \(alternate.width), ZUNORIENTEDHEIGHT = \(alternate.height)
            """)
        #expect(try match() == .metadata)
        if motion {
            try PhotosSQLiteTestBuilder.exec(database, """
                UPDATE ZASSET SET ZVIDEOCPDURATIONVALUE = 2000 WHERE Z_PK = \(key);
                UPDATE ZADDITIONALASSETATTRIBUTES SET ZVIDEOCPDURATIONTIMESCALE = 1000 WHERE ZASSET = \(key);
                """)
            #expect(try match() == nil)
        }
        try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZINTERNALRESOURCE SET ZDATALENGTH = 1")
        #expect(try match() == nil)
    }
}

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func hostedWriteLanes() async throws {
        let cases: [[String]] = [
            ["import", "frame.jpg"], ["edit", "asset", "--favorite"], ["album", "create", "Album"],
            ["album", "add", "album", "asset"], ["album", "remove", "album", "asset"]
        ]
        let home = URL(fileURLWithPath: "/tmp/photos-\(UUID().uuidString.prefix(8))")
        let environment = ["HOME": home.path, "GRANNY_BUILD_COMMIT": "fixture",
                           "GRANNY_APP_BUNDLE": home.appendingPathComponent("absent.app").path]
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let paths = PermissionHostPaths.default(environment: environment)
        let host = PermissionHostServer(paths: paths, buildCommit: "fixture") { request, _ in
            PermissionHostOneShotResult(exitCode: 0, stdout: Data(request.lane.rawValue.utf8), stderr: Data())
        }
        defer { try? FileManager.default.removeItem(at: home) }
        try host.start()
        do {
            for arguments in cases {
                for dryRun in [false, true] {
                    let args = ["photos"] + arguments + (dryRun ? ["--dry-run"] : [])
                    let lane = try await Self.cli(args, environment: environment)
                    #expect(lane == (dryRun ? "concurrent" : PermissionHostWireRequest.Lane.serializedWrite.rawValue))
                }
            }
        } catch {
            await host.stop()
            throw error
        }
        await host.stop()
    }

    private static func cli(_ args: [String], environment: [String: String]) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                        .deletingLastPathComponent().deletingLastPathComponent()
                    let candidates = [
                        root.appendingPathComponent(".build/debug/granny"),
                        root.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
                    ]
                    let bin = candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
                    guard let binary = bin else {
                        throw GrannyError(code: "missing_binary", message: "granny debug binary not found")
                    }
                    let process = Process()
                    process.executableURL = binary
                    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
                    process.arguments = args
                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    let output = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0, let text = String(data: output, encoding: .utf8) else {
                        throw GrannyError(code: "cli_failed", message: "Exit \(process.terminationStatus)")
                    }
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func knownFalseJSON() throws {
        func encoded<T>(_ item: T) throws -> [String: Any] where T: Codable & Equatable & Sendable {
            let output = PhotosOutput(meta: PhotosMeta(command: "photos"), results: [item])
            let data = try GrannyJSON.encode(GrannyEnvelope(meta: output.meta, results: output.results),
                                            preservingFalseFor: output.preservedFalseKeys)
            let envelope = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require((envelope["results"] as? [[String: Any]])?.first)
        }
        let local = PhotoExportReceipt(id: "ASSET", variant: .original, files: [])
        #expect(try encoded(local)["downloadedFromCloud"] as? Bool == false)
        #expect(try encoded(PhotoEXIFInfo(cameraModel: "Camera", flashFired: false))["flashFired"] as? Bool == false)
        #expect(try encoded(PhotoEXIFInfo(cameraModel: "Camera"))["flashFired"] == nil)
    }

    @Test func identicalIncomingFiles() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "duplicate")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine()
        let service = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)
        let first = root.appendingPathComponent("image.jpg")
        let copy = root.appendingPathComponent("copy.jpg")
        try SyntheticMediaGenerator.writeStillImage(to: first)
        try FileManager.default.copyItem(at: first, to: copy)
        let results = try await service.importAssets(PhotosImportRequest(paths: [first.path, copy.path])).results
        #expect(results.map(\.status) == [.imported, .skipped])
        let firstID = try #require(results.first?.id)
        #expect(results.last?.duplicateOf == firstID)
    }
}

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func cancellationReachesPhotoKitGate() async throws {
        let gate = PhotoKitRequestGate<Bool>()
        let cancelled = PhotoKitFlag()
        let task = Task { try await gate.value(deadline: .now + .seconds(5)) { cancelled.raise() } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cancelled.value)
        #expect(!gate.finish(.success(true)))
    }

    @Test func jpegDimensions() throws {
        let bitmap = try #require(CGContext(data: nil, width: 4096, height: 512, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let cgImage = try #require(bitmap.makeImage())
        let image = NSImage(cgImage: cgImage, size: .zero)
        let jpeg = try #require(PhotoKitPreviewExporter.jpegData(image))
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let result = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(result.width == 2048)
        #expect(result.height == 256)
    }

    @Test func exportRequiresRequestedResources() {
        let photo = asset("A", "frame.jpg").resources
        for (record, variant) in [
            (PhotoEngineAssetRecord(id: "A", isEdited: true, resources: photo), PhotoExportVariant.current),
            (PhotoEngineAssetRecord(id: "B", isLivePhoto: true, resources: photo), .original),
            (PhotoEngineAssetRecord(id: "C", isRawPair: true, resources: photo), .original)
        ] {
            #expect(throws: GrannyError.self) { try PhotosExportCoordinator.selectFiles(record, variant: variant) }
        }
    }

    @Test func corruptSystemDatabaseBlocksWrite() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "invalid-system")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        try Data("invalid".utf8).write(to: library.appendingPathComponent("database/Photos.sqlite"))
        let engine = FixturePhotosLibraryEngine()
        let service = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)
        await #expect(throws: GrannyError.self) { try await service.createAlbum(title: "Example") }
        #expect(try engine.fetchAlbums().isEmpty)
    }
}

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func preferFullIdentifier() {
        let full = "ASSET/L1/002"
        #expect(PhotoKitAssetLookup.localIdentifier(full) == full)
        #expect(PhotosLibraryIdentityBridge.preferredAssetIDs(["asset", "OTHER", full]) == [full, "OTHER"])
        #expect(PhotosLibraryIdentityBridge.assetUUID(full) == "ASSET")
    }

    @Test func protectedContainers() throws {
        let home = try Stage2WritesSupport.makeTempDir(prefix: "protected")
        defer { try? FileManager.default.removeItem(at: home) }
        for root in [home, GrannyPaths.homeDirectoryURL()] {
            let target = root.appendingPathComponent("Library/Containers/example/exports")
            #expect(throws: GrannyError.self) {
                try PhotosPathSafety.validatedOutputDirectory(target.path, homeDirectory: home,
                                                              systemLibrary: home.appendingPathComponent("System"))
            }
        }
    }
}

extension GrannyPhotosSuite.PhotosHardeningUnitTests {
    @Test func localResourceContradictsMissingPrimary() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "eviction")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let inputs = try await Stage2WritesSupport.seedIncomingAndExistingDuplicates(root: root, sysLib: library)
        let groups = try await PhotosInputPairGrouper.units(paths: inputs.passedPaths, noPair: false)
        let cloud = try #require(groups.first { $0.primary.url.lastPathComponent == "CLOUD_MATCH.JPG" })
        let database = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(database) }
        #expect(try PhotosImportDeduplicator.matches([cloud], library: library)[cloud.primary.url]?.kind == .metadata)
        try PhotosSQLiteTestBuilder.exec(database, """
            INSERT INTO ZINTERNALRESOURCE (ZASSET, ZDATASTORESUBTYPE, ZLOCALAVAILABILITY) VALUES (2, 1, 1)
            """)
        #expect(try PhotosImportDeduplicator.matches([cloud], library: library).isEmpty)
        try PhotosSQLiteTestBuilder.exec(database, """
            UPDATE ZINTERNALRESOURCE SET ZDATASTORESUBTYPE = 3 WHERE ZASSET = 2
            """)
        #expect(try PhotosImportDeduplicator.matches([cloud], library: library).isEmpty)
    }

    @Test func rawPairHeaderAndCaptureEvidence() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "raw-headers")
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = root.appendingPathComponent("example.dng")
        let jpeg = root.appendingPathComponent("example.jpg")
        func paired() async throws -> Bool {
            try await PhotosInputPairGrouper.units(paths: [raw.path, jpeg.path], noPair: false).count == 1
        }
        try SyntheticMediaGenerator.writeStillImage(to: jpeg, cameraModel: nil)
        try SyntheticMediaGenerator.writeStillImage(to: raw, type: .jpeg, cameraModel: nil)
        #expect(try await !paired())
        try SyntheticMediaGenerator.writeStillImage(to: raw, type: .tiff, width: 32, cameraModel: nil)
        #expect(try await !paired())
        try SyntheticMediaGenerator.writeStillImage(to: raw, type: .tiff, cameraModel: nil)
        #expect(try await paired())
        try SyntheticMediaGenerator.writeStillImage(to: raw, type: .tiff, cameraModel: "Camera A")
        #expect(try await !paired())
        try SyntheticMediaGenerator.writeStillImage(to: jpeg, width: 32, cameraModel: "Camera A")
        #expect(try await paired())
        try SyntheticMediaGenerator.writeStillImage(to: raw, type: .tiff, exifTimestamp: nil, cameraModel: "Camera A")
        #expect(try await !paired())
    }
}
