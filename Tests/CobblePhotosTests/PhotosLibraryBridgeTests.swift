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

    @Test func discoveryFindsSystemPicturesAndExplicitLibraries() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "discover-sources")
        defer { try? FileManager.default.removeItem(at: root) }
        let (system, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let pictures = system.deletingLastPathComponent()
        let sibling = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Archive.photoslibrary")
        let external = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "External.photoslibrary")
        let libraries = PhotosLibraryDiscovery(config: config).discover(library: external)
        let byPath = Dictionary(uniqueKeysWithValues: libraries.map { ($0.path, $0) })
        let systemInfo = try #require(byPath[PhotosLibraryIdentityBridge.canonical(system).path])
        #expect(systemInfo.isSystemLibrary)
        #expect(systemInfo.sources.contains("system") && systemInfo.sources.contains("pictures"))
        #expect(byPath[PhotosLibraryIdentityBridge.canonical(sibling).path]?.sources == ["pictures"])
        #expect(byPath[PhotosLibraryIdentityBridge.canonical(external).path]?.sources == ["explicit"])
        #expect(libraries.count == 3)
        #expect(!libraries.flatMap(\.sources).contains("spotlight"))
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
            _ = try service.requirePhotoKitSystemLibrary(libraryPath: backup.path)
            Issue.record("Accepted a copy identified only by the last-opened bookmark")
        } catch let error as SmithError {
            #expect(error.code == "library_identity_unverified")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
        try FileManager.default.removeItem(at: conventional)
        #expect(try service.requirePhotoKitSystemLibrary(libraryPath: backup.path).path ==
                PhotosLibraryIdentityBridge.canonical(backup).path)
    }

    @Test func availabilityCheckRequiresPhotosAuthorizationFirst() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "availability-auth")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let engine = FixturePhotosLibraryEngine(authStatus: .denied)
        do {
            _ = try service(for: config, engine: engine).requirePhotoKitSystemLibrary(libraryPath: nil)
            Issue.record("Accepted PhotoKit access without Photos authorization")
        } catch let error as SmithError {
            #expect(error.code == "photos_permission_required")
            #expect(error.missingPermission == "photos")
        }
        #expect(engine.availabilityChecks == 0)
    }

    @Test func availabilityCheckMatchesCanonicalSystemLibraryPath() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "availability-path")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let link = root.appendingPathComponent("Linked.photoslibrary")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: library)
        let engine = FixturePhotosLibraryEngine()
        let service = service(for: config, engine: engine)
        let canonical = PhotosLibraryIdentityBridge.canonical(library).path
        for path in [nil, library.path, link.path, library.path + "/"] {
            #expect(try service.requirePhotoKitSystemLibrary(libraryPath: path).path == canonical)
        }
        #expect(engine.availabilityChecks == 4)
        let other = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Other.photoslibrary")
        do {
            _ = try service.requirePhotoKitSystemLibrary(libraryPath: other.path)
            Issue.record("Accepted a library that is not the System Photo Library")
        } catch let error as SmithError {
            #expect(error.code == "non_system_library_unsupported")
        }
        #expect(engine.availabilityChecks == 4)
    }

    @Test func availabilityCheckDoesNotSamplePhotosDatabase() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "availability-nosqlite")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let path = library.appendingPathComponent("database/Photos.sqlite").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let engine = FixturePhotosLibraryEngine()
        #expect(try service(for: config, engine: engine).requirePhotoKitSystemLibrary(libraryPath: library.path).path
                == PhotosLibraryIdentityBridge.canonical(library).path)
        #expect(engine.availabilityChecks == 1)

        engine.failSystemLibraryAvailability = true
        do {
            _ = try service(for: config, engine: engine).requirePhotoKitSystemLibrary(libraryPath: nil)
            Issue.record("Accepted an unavailable PhotoKit System Photo Library")
        } catch let error as SmithError {
            #expect(error.code == "library_identity_unverified")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }
}
