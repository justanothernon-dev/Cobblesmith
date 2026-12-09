import Foundation
import SmithCore
@testable import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosWritesUnitTests {
    @Test("A matching filename cannot pair a movie with a different header identifier")
    func mismatchedLiveIdentifiers() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-pair")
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
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-local-original")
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
        #expect(throws: SmithError.self) { try PhotosImportDeduplicator.matches(units, library: library) }
    }

    @Test("Invalid edit patches are rejected before Photos permission is checked")
    func invalidEdits() async throws {
        let builders: [() throws -> PhotoEditPatch] = [
            { try PhotoEditPatch() }, { try PhotoEditPatch(rating: 6) },
            { try PhotoEditPatch(location: "0,0", clearLocation: true) },
            { try PhotoEditPatch(caption: "value", clearCaption: true) },
            { try PhotoEditPatch(location: "north") }
        ]
        for build in builders {
            do {
                _ = try build()
                Issue.record("Invalid patch was accepted")
            } catch let error as SmithError {
                #expect(error.code == "usage_error")
                #expect(error.exitCode == .usageError)
            }
        }
    }

    @Test("Readback ignores a concurrent change to an untouched field")
    func narrowReadbackIgnoresUntouchedFields() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-narrow-readback")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(assets: [PhotoEngineAssetRecord(id: "ASSET")])
        engine.concurrentChange = { snapshot in
            PhotoEditableSnapshot(isFavorite: snapshot.isFavorite, isHidden: true, creationDate: snapshot.creationDate,
                                  location: snapshot.location, caption: snapshot.caption, rating: snapshot.rating,
                                  keywords: snapshot.keywords)
        }
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)
        let receipt = try await service.editAssets(ids: ["ASSET"], patch: PhotoEditPatch(caption: "Harbor"))
        #expect(receipt.results.first?.changedFields == ["caption"])
        #expect(receipt.results.first?.after.caption == "Harbor")
        #expect(receipt.results.first?.after.isHidden == true)
        #expect(engine.appliedPatchesLog.count == 1)
    }

    @Test("Readback throws uncertain_write when a requested field does not match")
    func narrowReadbackRejectsRequestedFieldMismatch() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-narrow-mismatch")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(assets: [PhotoEngineAssetRecord(id: "ASSET")])
        engine.concurrentChange = { snapshot in
            PhotoEditableSnapshot(isFavorite: snapshot.isFavorite, isHidden: snapshot.isHidden,
                                  creationDate: snapshot.creationDate, location: snapshot.location,
                                  caption: "Overwritten", rating: snapshot.rating, keywords: snapshot.keywords)
        }
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)
        do {
            _ = try await service.editAssets(ids: ["ASSET"], patch: PhotoEditPatch(caption: "Harbor"))
            Issue.record("Expected uncertain_write when the requested caption reads back differently")
        } catch let error as SmithError {
            #expect(error.code == "uncertain_write")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == false)
        }
    }

    @Test("A missing asset rejects the whole edit or membership change")
    func missingAssetIsAtomic() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-missing")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(assets: [PhotoEngineAssetRecord(id: "ASSET")], albums: [
            PhotoEngineAlbumRecord(id: "ALBUM", title: "Batch", folderPath: "Review")
        ])
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)
        await #expect(throws: SmithError.self) {
            try await service.editAssets(ids: ["ASSET", "ABSENT"], patch: PhotoEditPatch(favorite: true))
        }
        await #expect(throws: SmithError.self) {
            try await service.addAlbumMembers(album: "review/batch", assetIDs: ["ASSET", "ABSENT"])
        }
        #expect(engine.appliedPatchesLog.isEmpty)
        #expect(try engine.fetchAlbumMembers(albumID: "ALBUM") == [])
    }

    @Test("Album membership changes enumerate members of the target Album only")
    func membershipFetchesTargetAlbumOnly() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-album-target")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(
            assets: [PhotoEngineAssetRecord(id: "ASSET-1"), PhotoEngineAssetRecord(id: "ASSET-2")],
            albums: [
                PhotoEngineAlbumRecord(id: "TARGET", title: "Trip"),
                PhotoEngineAlbumRecord(id: "OTHER", title: "Other")
            ],
            albumMembers: ["TARGET": ["ASSET-2"], "OTHER": ["ASSET-1"]]
        )
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)
        let receipt = try await service.addAlbumMembers(album: "Trip", assetIDs: ["ASSET-1", "ASSET-2"])
        #expect(receipt.results.first?.addedIds == ["ASSET-1"])
        #expect(receipt.results.first?.alreadyPresentIds == ["ASSET-2"])
        #expect(engine.memberFetches == ["TARGET", "TARGET"])
        #expect(try engine.fetchAlbumMembers(albumID: "TARGET") == ["ASSET-2", "ASSET-1"])
    }
}
