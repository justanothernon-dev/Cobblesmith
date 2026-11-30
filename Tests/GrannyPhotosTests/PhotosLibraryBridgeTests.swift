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

    @Test func bridgeVerifiesOnlyVisiblePersonalAndSyncedAssets() throws {
        let root = try Stage2WritesSupport.makeTempDir(prefix: "identity-sources")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
            ALTER TABLE ZASSET ADD COLUMN ZBUNDLESCOPE INTEGER;
            ALTER TABLE ZASSET ADD COLUMN ZCOMPLETE INTEGER;
            INSERT INTO ZASSET (ZUUID, ZDATECREATED, ZTRASHEDSTATE, ZBUNDLESCOPE, ZSAVEDASSETTYPE, ZCOMPLETE,
                                ZHIDDEN, ZAVALANCHEUUID, ZAVALANCHEPICKTYPE, ZCOLLECTIONSHARE) VALUES
                ('personal',   1, 0, 0,    3,    1,    0, NULL,    0, NULL),
                ('burst',      2, 0, 0,    3,    1,    0, 'group', 2, NULL),
                ('synced',     3, 0, 0,    6,    1,    0, NULL,    0, NULL),
                ('defaults',   4, 0, NULL, NULL, NULL, 0, NULL,    0, NULL),
                ('incomplete', 5, 0, 0,    3,    0,    0, NULL,    0, NULL),
                ('scope',      6, 0, 2,    3,    1,    0, NULL,    0, NULL),
                ('type',       7, 0, 0,    4,    1,    0, NULL,    0, NULL),
                ('shared',     8, 0, 2,    4,    1,    0, NULL,    0, 10),
                ('syndicated', 9, 0, 3,    12,   1,    0, NULL,    0, NULL),
                ('hidden',    10, 0, 0,    3,    1,    1, NULL,    0, NULL);
            """)
        let expectedIDs: Set<String> = ["PERSONAL", "BURST", "SYNCED", "DEFAULTS"]
        #expect(try Set(PhotosLibraryIdentityBridge.sampledAssetIDs(in: library)) == expectedIDs)
        try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: expectedIDs.count, ids: expectedIDs)
        #expect(throws: PhotosLibraryIdentityBridge.unverified) {
            try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: expectedIDs.count, ids: ["SHARED"])
        }
        #expect(throws: PhotosLibraryIdentityBridge.unverified) {
            try PhotosLibraryIdentityBridge.verifySQLite(in: library, photoKitCount: expectedIDs.count, ids: ["HIDDEN"])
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
