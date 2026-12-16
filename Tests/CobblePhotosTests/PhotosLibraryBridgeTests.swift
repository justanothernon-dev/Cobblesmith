import Foundation
import SmithCore
@testable import CobblePhotos
import Testing

extension CobblePhotosSuite.PhotosLibraryBridgeTests {
    private func service(
        for config: PhotosDiscoveryConfig, engine: FixturePhotosLibraryEngine = FixturePhotosLibraryEngine()
    ) -> PhotosService {
        PhotosService(discoveryConfig: config, libraryEngine: engine)
    }

    @Test func systemLibraryDiscoveryResolvesPreferencePlist() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "discover-system")
        defer { try? FileManager.default.removeItem(at: root) }
        let (system, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let discovered = PhotosLibraryDiscovery(config: config).systemLibrary
        #expect(discovered?.path == PhotosLibraryIdentityBridge.canonical(system).path)
    }

    @Test func distinctBookmarkAndConventionalLibrariesBlockPhotoKit() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "ambiguous")
        defer { try? FileManager.default.removeItem(at: root) }
        let (conventional, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let backup = root.appendingPathComponent("Backup.photoslibrary")
        try FileManager.default.copyItem(at: conventional, to: backup)
        let preferences = root.appendingPathComponent("Photos.plist")
        let plist = ["IPXDefaultLibraryURLBookmark": try backup.bookmarkData(options: [.minimalBookmark])]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: preferences)
        let config = PhotosDiscoveryConfig(homeDirectory: root, photosAppPlistURL: preferences)
        let service = service(for: config)
        do {
            _ = try service.requirePhotoKitSystemLibrary()
            Issue.record("Accepted a copy identified only by the last-opened bookmark")
        } catch let error as SmithError {
            #expect(error.code == "library_identity_unverified")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
        try FileManager.default.removeItem(at: conventional)
        #expect(try service.requirePhotoKitSystemLibrary().path ==
                PhotosLibraryIdentityBridge.canonical(backup).path)
    }

    @Test func availabilityCheckRequiresPhotosAuthorizationFirst() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "availability-auth")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(authStatus: .denied)
        do {
            _ = try service(for: config, engine: engine).requirePhotoKitSystemLibrary()
            Issue.record("Accepted PhotoKit access without Photos authorization")
        } catch let error as SmithError {
            #expect(error.code == "photos_permission_required")
            #expect(error.missingPermission == "photos")
        }
        #expect(engine.availabilityChecks == 0)
    }

    @Test func availabilityCheckDoesNotSamplePhotosDatabase() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "availability-nosqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let path = library.appendingPathComponent("database/Photos.sqlite").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let engine = FixturePhotosLibraryEngine()
        #expect(try service(for: config, engine: engine).requirePhotoKitSystemLibrary().path
                == PhotosLibraryIdentityBridge.canonical(library).path)
        #expect(engine.availabilityChecks == 1)

        engine.failSystemLibraryAvailability = true
        do {
            _ = try service(for: config, engine: engine).requirePhotoKitSystemLibrary()
            Issue.record("Accepted an unavailable PhotoKit System Photo Library")
        } catch let error as SmithError {
            #expect(error.code == "library_identity_unverified")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }
}
