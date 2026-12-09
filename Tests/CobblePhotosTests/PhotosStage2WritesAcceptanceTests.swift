import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing
import UniformTypeIdentifiers

extension CobblePhotosSuite.PhotosStage2WritesAcceptanceTests {
    @Test("Committed import pairs Live and RAW+JPEG inputs, skips SHA-256 and iCloud duplicates, and honors flags")
    func importAutoPairingTwoTierDedupeAndAlbumPlacement() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-s2-import")
        defer { try? FileManager.default.removeItem(at: root) }
        let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let incoming = try await Stage2WritesSupport.seedIncomingAndExistingDuplicates(root: root, sysLib: sysLib)

        let engine = FixturePhotosLibraryEngine(albums: [
            PhotoEngineAlbumRecord(id: "ALB-TRIPS", title: "Summer Review", isEditableUserAlbum: true)
        ])
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)

        let imported = try await service.importAssets(PhotosImportRequest(
            paths: incoming.passedPaths, album: "Summer Review"
        ))
        #expect(imported.results.filter { $0.status == .skipped && $0.matchKind == .sha256 }.count == 1)
        #expect(imported.results.filter { $0.status == .skipped && $0.matchKind == .metadata }.count == 1)
        let live = try #require(imported.results.first { $0.unitKind == "live_pair" })
        let raw = try #require(imported.results.first { $0.unitKind == "raw_pair" })
        #expect(live.status == .imported && live.sourcePaths.count == 2 && live.albumId == "ALB-TRIPS")
        #expect(raw.status == .imported && raw.sourcePaths.count == 2 && raw.albumId == "ALB-TRIPS")
        #expect(imported.results.filter { $0.status == .imported }.count == 2)
        #expect(imported.results.filter { $0.status == .skipped }.count == 2)
        #expect(engine.createdUnitsLog.count == 1)
        #expect(engine.createdUnitsLog.first?.albumID == "ALB-TRIPS")
        #expect(engine.createdUnitsLog.first?.units.map(\.unitKind).sorted() == ["live_pair", "raw_pair"])
        let createdIDs = imported.results.compactMap(\.id)
        #expect(createdIDs.count == 2)
        #expect(try engine.fetchAlbumMembers(albumID: "ALB-TRIPS").map(Set.init) == Set(createdIDs))
        let encoded = String(bytes: try JSONEncoder().encode(imported.results), encoding: .utf8) ?? ""
        #expect(!encoded.contains("previewed") && !encoded.contains("dryRun"))
        #expect(!imported.results.flatMap(\.sourcePaths).contains { $0.hasSuffix("UnpassedSibling.mov") })

        let unparied = try await service.importAssets(PhotosImportRequest(
            paths: incoming.livePairPaths, noPair: true, allowDuplicate: true
        ))
        #expect(unparied.results.filter { $0.status == .imported }.count == 2)
    }

    @Test("Edit checks permission, rejects locked targets before committing, and returns before and after receipts")
    func editPermissionLockedTargetExtendedMutationsAndUncertainWrite() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-s2-edit")
        defer { try? FileManager.default.removeItem(at: root) }
        let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        // PhotoKit writes never sample Photos.sqlite: an unreadable database must not block them.
        try Data("not a database".utf8).write(to: sysLib.appendingPathComponent("database/Photos.sqlite"))
        let assetID = "81000000-0000-0000-0000-000000000001"
        let lockedID = "81000000-0000-0000-0000-000000000002"
        let engine = FixturePhotosLibraryEngine(
            authStatus: .denied,
            assets: [
                PhotoEngineAssetRecord(id: assetID, canEditProperties: true),
                PhotoEngineAssetRecord(id: lockedID, canEditProperties: false)
            ]
        )
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)

        do {
            _ = try await service.editAssets(ids: [assetID], patch: PhotoEditPatch(favorite: true))
            Issue.record("Expected photos_permission_required while Photos access is denied")
        } catch let error as SmithError {
            #expect(error.code == "photos_permission_required")
            #expect(error.missingPermission == "photos")
        }
        #expect(engine.availabilityChecks == 0)

        engine.authStatus = .granted
        await #expect(throws: SmithError.self) {
            _ = try await service.editAssets(ids: [assetID, lockedID], patch: PhotoEditPatch(favorite: true))
        }
        #expect(engine.appliedPatchesLog.isEmpty)
        #expect(engine.availabilityChecks == 1)

        try await Stage2WritesSupport.assertExtendedEditAndUncertainReadback(
            service: service, engine: engine, assetID: assetID
        )
    }

    @Test("Album create, add, and remove are idempotent, surface ambiguity candidates, and never delete assets")
    func albumCreateAddRemoveAmbiguityAndErrorMapping() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-s2-album")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let assetOne = "82000000-0000-0000-0000-000000000001"
        let engine = FixturePhotosLibraryEngine(
            assets: [PhotoEngineAssetRecord(id: assetOne)],
            albums: [
                PhotoEngineAlbumRecord(id: "A-1", title: "Highlights", folderPath: "2025", isEditableUserAlbum: true),
                PhotoEngineAlbumRecord(id: "A-2", title: "Highlights", folderPath: "2026", isEditableUserAlbum: true),
                PhotoEngineAlbumRecord(id: "A-SHARED", title: "Shared Trip", isEditableUserAlbum: false)
            ]
        )
        let service = Stage2WritesSupport.makeService(config: config, engine: engine)

        do {
            _ = try await service.addAlbumMembers(album: "Highlights", assetIDs: [assetOne])
            Issue.record("Expected ambiguous_target when multiple user Albums share Highlights")
        } catch let error as SmithError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates?.count == 2)
        }

        await #expect(throws: SmithError.self) {
            _ = try await service.addAlbumMembers(album: "Shared Trip", assetIDs: [assetOne])
        }

        let created = try await service.createAlbum(title: "Cleanup Review")
        let createdID = try #require(created.results.first?.id)

        let firstAdd = try await service.addAlbumMembers(album: createdID, assetIDs: [assetOne])
        #expect(firstAdd.results.first?.addedIds == [assetOne])
        let secondAdd = try await service.addAlbumMembers(album: createdID, assetIDs: [assetOne])
        #expect(secondAdd.results.first?.addedIds.isEmpty == true)
        #expect(secondAdd.results.first?.alreadyPresentIds == [assetOne])

        let removed = try await service.removeAlbumMembers(album: createdID, assetIDs: [assetOne])
        #expect(removed.results.first?.removedIds == [assetOne])
        #expect(engine.deletedAssetIDs.isEmpty)
        #expect(try engine.fetchAssets(ids: [assetOne]).count == 1)

        engine.simulatedErrorByAssetID[assetOne] = NSError(domain: "PHPhotosErrorDomain", code: 3311, userInfo: nil)
        do {
            _ = try await service.editAssets(ids: [assetOne], patch: PhotoEditPatch(favorite: true))
            Issue.record("Expected PHPhotosErrorDomain 3311 to translate to permission error")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.missingPermission == "photos")
        }
    }
}
