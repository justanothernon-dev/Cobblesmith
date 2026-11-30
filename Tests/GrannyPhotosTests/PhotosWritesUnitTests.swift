import Foundation
import GrannyCore
@testable import GrannyPhotos
import SQLite3
import Testing

extension GrannyPhotosSuite.PhotosWritesUnitTests {
    @Test("A matching filename cannot pair a movie with a different header identifier")
    func mismatchedLiveIdentifiers() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-pair")
        defer { try? FileManager.default.removeItem(at: root) }
        let still = root.appendingPathComponent("frame.jpg")
        let movie = root.appendingPathComponent("frame.mov")
        try SyntheticMediaGenerator.writeStillImage(to: still, liveContentIdentifier: "still-id")
        try await SyntheticMediaGenerator.writeQuickTimeMovie(to: movie, liveContentIdentifier: "motion-id")
        try Data().write(to: root.appendingPathComponent("ignored.txt"))
        let units = try await PhotosInputPairGrouper.units(paths: [root.path, still.path], noPair: false)
        #expect(units.map(\.input.unitKind) == ["single", "single"])
    }

    @Test("A local hash mismatch cannot fall back to matching metadata")
    func localOriginalRequiresIdenticalBytes() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-local-original")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let input = root.appendingPathComponent("frame.jpg")
        try SyntheticMediaGenerator.writeStillImage(to: input, exifTimestamp: nil)
        let units = try await PhotosInputPairGrouper.units(paths: [input.path], noPair: false)
        let file = try #require(units.first?.primary)
        let database = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(database) }
        try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: "EXISTING", filename: "existing.jpg", originalFilename: "FRAME.JPG",
            width: file.width, height: file.height, originalFileSize: Int64(file.size)
        ))
        let folder = library.appendingPathComponent("originals/0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("existing.jpg")
        try Data(repeating: 0, count: file.size).write(to: original)
        #expect(try PhotosImportDeduplicator.matches(units, library: library).isEmpty)
        try FileManager.default.removeItem(at: original)
        #expect(try PhotosImportDeduplicator.matches(units, library: library)[file.url]?.kind == .metadata)

        // An out-of-bundle symlink is neither a local original nor evidence of iCloud eviction.
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: input)
        #expect(throws: GrannyError.self) { try PhotosImportDeduplicator.matches(units, library: library) }
    }

    @Test("Invalid edit requests are rejected before Photos permission is checked")
    func invalidEdits() async throws {
        let denied = FixturePhotosLibraryEngine(authStatus: .denied)
        let service = PhotosService(
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            libraryEngine: denied
        )
        let requests = [PhotosEditRequest(ids: ["A"]), PhotosEditRequest(ids: ["A"], rating: 6),
                        PhotosEditRequest(ids: ["A"], location: "0,0", clearLocation: true),
                        PhotosEditRequest(ids: ["A"], caption: "value", clearCaption: true)]
        for request in requests {
            do {
                _ = try await service.editAssets(request)
                Issue.record("Invalid request was accepted")
            } catch let error as GrannyError {
                #expect(error.code == "usage_error")
            }
        }
        #expect(denied.appliedMutationsLog.isEmpty)
    }

    @Test("A missing asset rejects the whole edit or membership change")
    func missingAssetIsAtomic() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(assets: [PhotoEngineAssetRecord(id: "ASSET")], albums: [
            PhotoEngineAlbumRecord(id: "ALBUM", title: "Batch", folderPath: "Review")
        ])
        let service = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)
        await #expect(throws: GrannyError.self) {
            try await service.editAssets(PhotosEditRequest(ids: ["ASSET", "ABSENT"], favorite: true))
        }
        await #expect(throws: GrannyError.self) {
            try await service.addAlbumMembers(album: "review/batch", assetIDs: ["ASSET", "ABSENT"])
        }
        #expect(engine.appliedMutationsLog.isEmpty)
        #expect(try engine.fetchAlbums().first?.memberAssetIds == [])
        let receipt = try await service.addAlbumMembers(album: "review/batch", assetIDs: ["ASSET"], dryRun: true)
        #expect(receipt.results.first?.addedIds == ["ASSET"])
        #expect(try engine.fetchAlbums().first?.memberAssetIds == [])
    }
}
