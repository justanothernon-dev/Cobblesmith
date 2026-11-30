import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing
import UniformTypeIdentifiers

@Suite("Photos Stage 2 Import Pairing, Deduplication, Metadata Edits, and Albums Acceptance")
struct PhotosStage2WritesAcceptanceTests {
    @Test("Import automatically pairs Live and RAW+JPEG inputs, skips SHA-256 and iCloud duplicates, and honors flags")
    func importAutoPairingTwoTierDedupeAndAlbumPlacement() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-s2-import")
        defer { try? FileManager.default.removeItem(at: root) }
        let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let incoming = try await Stage2WritesSupport.seedIncomingAndExistingDuplicates(root: root, sysLib: sysLib)

        let engine = FixturePhotosLibraryEngine(albums: [
            PhotoEngineAlbumRecord(id: "ALB-TRIPS", title: "Summer Review", isEditableUserAlbum: true)
        ])
        let service = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)

        let dryRun = try await service.importAssets(PhotosImportRequest(
            paths: incoming.passedPaths, album: "Summer Review", dryRun: true
        ))
        #expect(dryRun.meta.dryRun == true)
        #expect(engine.createdUnitsLog.isEmpty)
        #expect(dryRun.results.filter { $0.status == .skipped && $0.matchKind == .sha256 }.count == 1)
        #expect(dryRun.results.filter { $0.status == .skipped && $0.matchKind == .metadata }.count == 1)
        #expect(dryRun.results.contains { $0.unitKind == "live_pair" && $0.status == .previewed })
        #expect(dryRun.results.contains { $0.unitKind == "raw_pair" && $0.status == .previewed })

        let imported = try await service.importAssets(PhotosImportRequest(
            paths: incoming.passedPaths, album: "Summer Review"
        ))
        #expect(imported.results.filter { $0.status == .imported }.count == 2)
        #expect(imported.results.filter { $0.status == .skipped }.count == 2)
        #expect(engine.createdUnitsLog.first?.albumID == "ALB-TRIPS")
        #expect(!imported.results.flatMap(\.sourcePaths).contains { $0.hasSuffix("UnpassedSibling.mov") })

        let unparied = try await service.importAssets(PhotosImportRequest(
            paths: incoming.livePairPaths, noPair: true, allowDuplicate: true
        ))
        #expect(unparied.results.filter { $0.status == .imported }.count == 2)
    }

    @Test("Edit rejects --title in 0 ms, rejects mixed 27+ flags atomically on 26, and applies 26 and 27 mutations")
    func editTitleRejectionMacOS26Vs27AndUncertainWrite() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-s2-edit")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let assetID = "81000000-0000-0000-0000-000000000001"
        let lockedID = "81000000-0000-0000-0000-000000000002"
        let engine = FixturePhotosLibraryEngine(
            authStatus: .denied,
            assets: [
                PhotoEngineAssetRecord(id: assetID, canEditProperties: true),
                PhotoEngineAssetRecord(id: lockedID, canEditProperties: false)
            ]
        )
        let service26 = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)

        do {
            _ = try await service26.editAssets(PhotosEditRequest(ids: [assetID], title: "Legacy Title"))
            Issue.record("Expected unsupported_field on --title before checking Photos permission")
        } catch let error as GrannyError {
            #expect(error.code == "unsupported_field")
            #expect(error.exitCode == .usageError)
            let guidance = (error.message + " " + (error.remediation ?? "") + " " + (error.hint ?? ""))
            #expect(guidance.contains("--caption"))
        }

        engine.authStatus = .granted
        do {
            _ = try await service26.editAssets(PhotosEditRequest(
                ids: [assetID], favorite: true, caption: "Should Not Partially Apply"
            ))
            Issue.record("Expected atomic macos_27_required pre-flight rejection on macOS 26")
        } catch let error as GrannyError {
            #expect(error.code == "macos_27_required")
            #expect(engine.appliedMutationsLog.isEmpty)
        }

        await #expect(throws: GrannyError.self) {
            _ = try await service26.editAssets(PhotosEditRequest(ids: [lockedID], favorite: true))
        }

        let service27 = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 27)
        try await Stage2WritesSupport.assertMacOS27EditAndUncertainReadback(
            service27: service27, engine: engine, assetID: assetID
        )
    }

    @Test("Album create, add, and remove are idempotent, surface ambiguity candidates, and never delete assets")
    func albumCreateAddRemoveAmbiguityAndErrorMapping() async throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "granny-s2-album")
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
        let service = Stage2WritesSupport.makeService(config: config, engine: engine, osMajor: 26)

        do {
            _ = try await service.addAlbumMembers(album: "Highlights", assetIDs: [assetOne])
            Issue.record("Expected ambiguous_target when multiple user Albums share Highlights")
        } catch let error as GrannyError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.candidates?.count == 2)
        }

        await #expect(throws: GrannyError.self) {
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
            _ = try await service.editAssets(PhotosEditRequest(ids: [assetOne], favorite: true))
            Issue.record("Expected PHPhotosErrorDomain 3311 to translate to permission error")
        } catch let error as GrannyError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.missingPermission == "photos")
        }
    }
}
