import Foundation
import GrannyCore
@testable import GrannyPhotos
import SQLite3
import Testing

extension GrannyPhotosSuite.PhotosLibraryBridgeTests {
    private func service(for config: PhotosDiscoveryConfig) -> PhotosService {
        PhotosService(discoveryConfig: config,
                      operatingSystemVersion: .init(majorVersion: 26, minorVersion: 0, patchVersion: 0),
                      libraryEngine: FixturePhotosLibraryEngine())
    }

    @Test func sqliteCountAndBidirectionalSamples() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "identity-sample")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, _) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
            WITH RECURSIVE sequence(n) AS (VALUES (1) UNION ALL SELECT n+1 FROM sequence WHERE n < 52)
            INSERT INTO ZASSET (Z_PK, ZUUID, ZDATECREATED, ZTRASHEDSTATE)
            SELECT n, 'sample' || n, n, n=52 FROM sequence;
            """)
        let samples = try PhotosLibraryIdentityBridge.sampledAssetIDs(in: library)
        #expect(Set(samples) == Set((1...51).filter { $0 != 26 }.map { "SAMPLE\($0)" }))
        try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: 51, ids: ["SAMPLE1", "SAMPLE51"])
        #expect(throws: PhotosLibraryIdentityBridge.unverified) {
            try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: 50, ids: ["SAMPLE1"])
        }
        #expect(throws: PhotosLibraryIdentityBridge.unverified) {
            try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: 51, ids: ["SAMPLE52"])
        }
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
        let config = PhotosDiscoveryConfig(homeDirectory: root, photosAppPlistURL: preferences,
                                           spotlightLibraryPaths: [])
        let service = service(for: config)
        do {
            _ = try service.requirePhotoKitSystemLibrary(libraryPath: backup.path)
            Issue.record("Accepted a copy identified only by the last-opened bookmark")
        } catch let error as GrannyError {
            #expect(error.code == "library_identity_unverified")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
        try FileManager.default.removeItem(at: conventional)
        #expect(try service.requirePhotoKitSystemLibrary(libraryPath: backup.path).path ==
                PhotosLibraryIdentityBridge.canonical(backup).path)
    }

    @Test func unreadableDatabaseBlocksPhotoKitEvenWithPhotosAuthorization() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "unreadable")
        defer { try? FileManager.default.removeItem(at: root) }
        let (library, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let path = library.appendingPathComponent("database/Photos.sqlite").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let service = service(for: config)
        do {
            _ = try service.requirePhotoKitSystemLibrary(libraryPath: library.path)
            Issue.record("Accepted a Photo Library with an unreadable database")
        } catch let error as GrannyError {
            #expect(error.code == "full_disk_access_required")
            #expect(error.missingPermission == "full_disk_access")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }
    }
}
