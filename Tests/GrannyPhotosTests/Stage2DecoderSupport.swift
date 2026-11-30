import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3

enum Stage2DecoderSupport {
    static func seedPeoplePetsAndOrientations(in bundle: URL) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
        INSERT INTO ZPERSON (Z_PK, ZPERSONUUID, ZFULLNAME, ZDISPLAYNAME, ZTYPE, ZMANUALORDER, ZDETECTIONTYPE)
        VALUES
            (1, 'P1000000-0000-0000-0000-000000000001', 'Alex Rivera', 'Alex Rivera', 1, 1, 1),
            (2, 'P1000000-0000-0000-0000-000000000002', 'Alex Rivera', 'Alex Rivera', 0, 2, 1),
            (3, 'P1000000-0000-0000-0000-000000000003', 'Mochi', 'Mochi', 1, 0, 3),
            (4, 'P1000000-0000-0000-0000-000000000004', '', '', 0, 9, 1);
        """)

        for orientation in 1...8 {
            let uuid = String(format: "61000000-0000-0000-0000-%012d", orientation)
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: orientation, uuid: uuid, filename: "ORIENT_\(orientation).JPG",
                originalFilename: "Orient_\(orientation).JPG", width: 4000, height: 3000,
                orientation: orientation, dateCreated: Double(786_300_000 + orientation)
            ))
            let personPK = orientation <= 4 ? 1 : 2
            try PhotosSQLiteTestBuilder.exec(handle, """
            INSERT INTO ZDETECTEDFACE (
                Z_PK, ZUUID, ZASSETFORFACE, ZPERSONFORFACE, ZCENTERX, ZCENTERY, ZSIZE,
                ZSOURCEWIDTH, ZSOURCEHEIGHT, ZDETECTIONTYPE
            ) VALUES (
                \(orientation), 'FACE-\(orientation)', \(orientation), \(personPK), 0.35, 0.65, 0.20, 4000, 3000, 1
            );
            """)
        }

        try seedPetAssetsAndFaces(handle)
    }

    private static func seedPetAssetsAndFaces(_ handle: OpaquePointer) throws {
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
            primaryKey: 99, uuid: "61000000-0000-0000-0000-000000000099",
            filename: "DOG_VISIBLE.JPG", originalFilename: "DogVisible.JPG",
            width: 3000, height: 4000, orientation: 6
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
            primaryKey: 100, uuid: "61000000-0000-0000-0000-000000000100",
            filename: "DOG_HIDDEN.JPG", originalFilename: "DogHidden.JPG", hidden: 1
        ))
        try PhotosSQLiteTestBuilder.exec(handle, """
        INSERT INTO ZDETECTEDFACE (
            Z_PK, ZUUID, ZASSETFORFACE, ZPERSONFORFACE, ZCENTERX, ZCENTERY, ZSIZE,
            ZSOURCEWIDTH, ZSOURCEHEIGHT, ZDETECTIONTYPE, ZBODYCENTERX, ZBODYCENTERY, ZBODYWIDTH, ZBODYHEIGHT
        ) VALUES
            (99, 'FACE-DOG-1', 99, 3, 0.0, 0.0, 0.0, 3000, 4000, 3, 0.5, 0.5, 0.4, 0.3),
            (100, 'FACE-DOG-2', 100, 3, 0.5, 0.5, 0.2, 3000, 4000, 3, 0.5, 0.5, 0.4, 0.3),
            (101, 'FACE-ANON', 99, 4, 0.25, 0.25, 0.15, 3000, 4000, 1, NULL, NULL, NULL, NULL);
        INSERT INTO ZEXTENDEDATTRIBUTES (
            Z_PK, ZASSET, ZCAMERAMAKE, ZCAMERAMODEL, ZLENSMODEL, ZISO, ZAPERTURE, ZSHUTTERSPEED, ZFOCALLENGTH
        ) VALUES (99, 99, 'SyntheticCorp', 'SyntheticMirrorless R5', '24-70mm f/2.8', 200, 2.8, 0.004, 50.0);
        UPDATE ZASSET SET ZEXTENDEDATTRIBUTES = 99 WHERE Z_PK = 99;
        INSERT INTO ZINTERNALRESOURCE (
            Z_PK, ZASSET, ZDATASTORESUBTYPE, ZRESOURCETYPE, ZCOMPACTUTI, ZDATALENGTH, ZLOCALAVAILABILITY
        ) VALUES (99, 99, 1, 0, '1', 524288, 1);
        """)
    }

    static func seedPlacesAndSharedAlbums(in bundle: URL, band: SyntheticPhotosSchemaBand) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: "62000000-0000-0000-0000-000000000001",
            filename: "SHARED_PARK.JPG", originalFilename: "SharedPark.JPG",
            latitude: 40.7128, longitude: -74.0060
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 2, uuid: "62000000-0000-0000-0000-000000000002",
            filename: "UNKNOWN_ARCH.JPG", originalFilename: "UnknownArch.JPG"
        ))

        let validBlob = try SyntheticSearchAndPlaceGenerator.makePlaceArchive(placeInfos: [
            PlaceInfoSeed(name: "Pier 57 Park", placeType: 8, area: 12.0),
            PlaceInfoSeed(name: "Coastal City", placeType: 4, area: 450.0)
        ])
        let badBlob = SyntheticSearchAndPlaceGenerator.makeUnknownClassArchive()
        try bindPlaceArchive(handle, attrPK: 1, blob: validBlob, isValid: 1)
        try bindPlaceArchive(handle, attrPK: 2, blob: badBlob, isValid: 1)

        let roleCol = band.isMacOS27OrNewer ? "ZCPLROLE" : "ZROLE"
        try PhotosSQLiteTestBuilder.exec(handle, """
        INSERT INTO ZSHARE (Z_PK, Z_ENT, ZUUID, ZTITLE, ZTRASHEDSTATE)
        VALUES (50, \(band.collectionShareEnt), '5A000000-0000-0000-0000-000000000050', 'Family Crew', 0);
        UPDATE ZASSET SET ZCOLLECTIONSHARE = 50 WHERE Z_PK = 1;
        INSERT INTO ZSHAREPARTICIPANT (Z_PK, ZSHARE, ZEMAILADDRESS, ZHASHEDPERSONID, ZISCURRENTUSER, \(roleCol))
        VALUES (1, 50, 'owner@example.test', 'HASH-OWNER', 1, 1);
        INSERT INTO ZCLOUDSHAREDCOMMENT (
            Z_PK, ZUUID, ZISLIKE, ZISMYCOMMENT, ZCOMMENTDATE, ZCOMMENTTEXT,
            ZCOMMENTERHASHEDPERSONID, ZCOMMENTEDASSET, ZLIKEDASSET
        ) VALUES
            (1, 'C1', 1, 0, 786300100, NULL, 'HASH-OWNER', NULL, 1),
            (2, 'C2', 0, 1, 786300200, 'Love this harbor light!', 'HASH-OWNER', 1, NULL);
        """)
    }

    static func seedSingleAsset(in bundle: URL, band: SyntheticPhotosSchemaBand, uuid: String) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: uuid, filename: "LABEL_1.JPG", originalFilename: "Label1.JPG"
        ))
    }

    private static func bindPlaceArchive(
        _ handle: OpaquePointer,
        attrPK: Int,
        blob: Data,
        isValid: Int
    ) throws {
        var stmt: OpaquePointer?
        let sql = "UPDATE ZADDITIONALASSETATTRIBUTES SET ZREVERSELOCATIONDATA = ?, "
            + "ZREVERSELOCATIONDATAISVALID = ? WHERE Z_PK = ?;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw GrannyError(code: "prep_failed", message: "Failed preparing place update.")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = blob.withUnsafeBytes { raw in
            sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(blob.count), transient)
        }
        sqlite3_bind_int(stmt, 2, Int32(isValid))
        sqlite3_bind_int(stmt, 3, Int32(attrPK))
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw GrannyError(code: "step_failed", message: "Failed updating place blob.")
        }
    }

    static func makeService(home: URL) -> PhotosService {
        PhotosService(
            discoveryConfig: PhotosDiscoveryConfig(homeDirectory: home, spotlightLibraryPaths: []),
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)
        )
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
