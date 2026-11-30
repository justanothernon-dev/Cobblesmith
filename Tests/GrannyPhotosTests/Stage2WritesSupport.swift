import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing
import UniformTypeIdentifiers

enum Stage2WritesSupport {
    struct IncomingBatch {
        let passedPaths: [String]
        let livePairPaths: [String]
    }

    static func makeSystemLibrary(in root: URL) throws -> (URL, PhotosDiscoveryConfig) {
        let pictures = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let sysLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Photos Library.photoslibrary")
        let config = PhotosDiscoveryConfig(homeDirectory: root, spotlightLibraryPaths: [])
        return (sysLib, config)
    }

    static func seedIncomingAndExistingDuplicates(root: URL, sysLib: URL) async throws -> IncomingBatch {
        let incomingDir = root.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: incomingDir, withIntermediateDirectories: true)

        let liveStill = incomingDir.appendingPathComponent("LIVE_01.JPG")
        let liveMov = incomingDir.appendingPathComponent("LIVE_01.MOV")
        try SyntheticMediaGenerator.writeStillImage(
            to: liveStill, liveContentIdentifier: "LIVE-PAIR-ID-777"
        )
        try await SyntheticMediaGenerator.writeQuickTimeMovie(
            to: liveMov, liveContentIdentifier: "LIVE-PAIR-ID-777"
        )
        let unpassedSibling = incomingDir.appendingPathComponent("UnpassedSibling.mov")
        try await SyntheticMediaGenerator.writeQuickTimeMovie(
            to: unpassedSibling, liveContentIdentifier: "OTHER-ID-999"
        )

        let rawDNG = incomingDir.appendingPathComponent("RAW_02.DNG")
        let rawJPG = incomingDir.appendingPathComponent("RAW_02.JPG")
        let rawType = UTType("com.adobe.raw-image") ?? .tiff
        try SyntheticMediaGenerator.writeStillImage(
            to: rawDNG, type: rawType, width: 80, height: 60,
            exifTimestamp: "2026:08:10 14:20:00", cameraModel: "ProCam Z"
        )
        try SyntheticMediaGenerator.writeStillImage(
            to: rawJPG, type: .jpeg, width: 80, height: 60,
            exifTimestamp: "2026:08:10 14:20:00", cameraModel: "ProCam Z"
        )

        let origSubdir = sysLib.appendingPathComponent("originals/0", isDirectory: true)
        try FileManager.default.createDirectory(at: origSubdir, withIntermediateDirectories: true)
        let existingOnDisk = origSubdir.appendingPathComponent("EXISTING_MASTER.JPG")
        try SyntheticMediaGenerator.writeStillImage(
            to: existingOnDisk, width: 40, height: 40, exifTimestamp: "2026:05:01 08:00:00"
        )
        let renamedCopy = incomingDir.appendingPathComponent("RENAMED_COPY.JPG")
        try FileManager.default.copyItem(at: existingOnDisk, to: renamedCopy)
        let onDiskSize = (try FileManager.default.attributesOfItem(atPath: existingOnDisk.path)[.size] as? Int64) ?? 0

        let cloudEvictedInput = incomingDir.appendingPathComponent("CLOUD_MATCH.JPG")
        try SyntheticMediaGenerator.writeStillImage(
            to: cloudEvictedInput, width: 96, height: 72, exifTimestamp: "2026:06:15 12:00:00"
        )
        let cloudSize = (try FileManager.default.attributesOfItem(atPath: cloudEvictedInput.path)[.size] as? Int64) ?? 0

        try seedDuplicateSQLiteRows(sysLib: sysLib, onDiskSize: onDiskSize, cloudSize: cloudSize)

        let passed = [
            liveStill.path, liveMov.path, rawDNG.path, rawJPG.path, renamedCopy.path, cloudEvictedInput.path
        ]
        return IncomingBatch(passedPaths: passed, livePairPaths: [liveStill.path, liveMov.path])
    }

    private static func seedDuplicateSQLiteRows(sysLib: URL, onDiskSize: Int64, cloudSize: Int64) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: sysLib.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: "D0000000-0000-0000-0000-000000000001",
            filename: "EXISTING_MASTER.JPG", originalFilename: "OriginalMaster.JPG",
            directory: "0", width: 40, height: 40, originalFileSize: onDiskSize
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
            primaryKey: 2, uuid: "D0000000-0000-0000-0000-000000000002",
            filename: "EVICTED_MASTER.JPG", originalFilename: "CLOUD_MATCH.JPG",
            directory: "9", width: 96, height: 72, originalFileSize: cloudSize
        ))
        try PhotosSQLiteTestBuilder.exec(
            handle,
            "UPDATE ZADDITIONALASSETATTRIBUTES SET ZEXIFTIMESTAMPSTRING = '2026:06:15 12:00:00' WHERE Z_PK = 2;"
        )
    }

    static func assertMacOS27EditAndUncertainReadback(
        service27: PhotosService,
        engine: FixturePhotosLibraryEngine,
        assetID: String
    ) async throws {
        let preview = try await service27.editAssets(PhotosEditRequest(
            ids: [assetID], favorite: true, caption: "Evening Pier", rating: 5, addKeywords: ["pier"], dryRun: true
        ))
        #expect(preview.meta.dryRun == true && engine.appliedMutationsLog.isEmpty)
        #expect(preview.results.first?.after.caption == "Evening Pier")

        let committed = try await service27.editAssets(PhotosEditRequest(
            ids: [assetID], favorite: true, location: "40.7,-74.0", caption: "Evening Pier",
            rating: 5, addKeywords: ["pier"]
        ))
        #expect(committed.results.first?.after.isFavorite == true)
        #expect(committed.results.first?.after.rating == 5)
        #expect(committed.results.first?.after.keywords == ["pier"])

        engine.failPostCommitReadback = true
        do {
            _ = try await service27.editAssets(PhotosEditRequest(ids: [assetID], hidden: true))
            Issue.record("Expected uncertain_write when post-commit readback fails")
        } catch let error as GrannyError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)
        }
    }

    static func makeService(
        config: PhotosDiscoveryConfig,
        engine: any PhotosLibraryEngine,
        osMajor: Int
    ) -> PhotosService {
        PhotosService(
            discoveryConfig: config,
            operatingSystemVersion: OperatingSystemVersion(majorVersion: osMajor, minorVersion: 0, patchVersion: 0),
            libraryEngine: engine
        )
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
