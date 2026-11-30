import AppKit
import ImageIO
import Foundation
import GrannyCore
@testable import GrannyPhotos
import SQLite3
import Testing

struct PhotosHardeningUnitTests {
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
        #expect(try PhotosImportDeduplicator.matches(pairs, library: library).isEmpty)
        for (index, pair) in pairs.enumerated() {
            let key = 10 + index
            if pair.alternate?.kind == .movie {
                try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZASSET SET ZKINDSUBTYPE = 2 WHERE Z_PK = \(key)")
            } else {
                try PhotosSQLiteTestBuilder.exec(database, """
                    INSERT INTO ZINTERNALRESOURCE (ZASSET, ZDATASTORESUBTYPE, ZCOMPACTUTI) VALUES (\(key), 17, '9')
                    """)
            }
        }
        #expect(try PhotosImportDeduplicator.matches(pairs, library: library).count == pairs.count)
    }
}

extension PhotosHardeningUnitTests {
    @Test(arguments: [["import", "frame.jpg"], ["edit", "asset", "--favorite"], ["album", "create", "Album"],
                      ["album", "add", "album", "asset"], ["album", "remove", "album", "asset"]])
    func hostedWriteLanes(arguments: [String]) async throws {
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
            for dryRun in [false, true] {
                let args = ["photos"] + arguments + (dryRun ? ["--dry-run"] : [])
                let lane = try Self.cli(args, environment: environment)
                #expect(lane == (dryRun ? "concurrent" : PermissionHostWireRequest.Lane.serializedWrite.rawValue))
            }
        } catch {
            await host.stop()
            throw error
        }
        await host.stop()
    }

    private static func cli(_ args: [String], environment: [String: String]) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/granny")
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return try #require(String(data: output, encoding: .utf8))
    }
}

extension PhotosHardeningUnitTests {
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

extension PhotosHardeningUnitTests {
    @Test func cancellationReachesPhotoKitGate() async throws {
        let gate = PhotoKitRequestGate<Bool>()
        let cancelled = PhotoKitFlag()
        let task = Task { try await gate.value(timeoutSeconds: 5) { cancelled.raise() } }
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

extension PhotosHardeningUnitTests {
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
