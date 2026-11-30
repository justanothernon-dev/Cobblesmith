import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing

extension GrannyPhotosSuite.PhotosDuplicatesAcceptanceTests {
    @Test("Duplicates groups personal exact copies, picks deterministic keeper, excludes shared, and supports options")
    func duplicatesPersonalExactKeeperAndOptions() throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-dups-exact")
        defer { try? FileManager.default.removeItem(at: root) }

        for band in [SyntheticPhotosSchemaBand.band261, .band270] {
            let bundle = try DuplicatesFixture.makeExactBundle(
                in: root, name: "Exact-\(band.modelVersion).photoslibrary", band: band
            )
            let run = try PhotosCLITestHelper.run(["photos", "duplicates", "--library", bundle.path, "--direct"])
            #expect(run.exitCode == 0, "duplicates failed: \(run.stdout) \(run.stderr)")
            let json = try PhotosCLITestHelper.parseJSON(run.stdout)
            let meta = try #require(json["meta"] as? [String: Any])
            let groups = try #require(json["results"] as? [[String: Any]])
            #expect(groups.count == 3)
            #expect((meta["totalReclaimableBytes"] as? NSNumber)?.int64Value == 18_500_000)

            let groupB = groups[0]
            #expect((groupB["keeper"] as? [String: Any])?["id"] as? String == DuplicatesFixture.vidAlbumID)
            #expect(DuplicatesFixture.extraIDs(groupB) == [DuplicatesFixture.vidEditedID])
            #expect(groupB["matchKind"] as? String == "exact")
            #expect((groupB["bytesPerCopy"] as? NSNumber)?.int64Value == 9_000_000)
            #expect((groupB["reclaimableBytes"] as? NSNumber)?.int64Value == 9_000_000)

            let groupA = groups[1]
            #expect((groupA["keeper"] as? [String: Any])?["id"] as? String == DuplicatesFixture.imgFavID)
            #expect(Set(DuplicatesFixture.extraIDs(groupA)) == Set([
                DuplicatesFixture.imgPlainID, DuplicatesFixture.imgAlbumEditedID
            ]))
            #expect((groupA["reclaimableBytes"] as? NSNumber)?.int64Value == 8_000_000)

            let groupC = groups[2]
            #expect((groupC["keeper"] as? [String: Any])?["id"] as? String == DuplicatesFixture.smallEditedID)
            #expect(DuplicatesFixture.extraIDs(groupC) == [DuplicatesFixture.smallPlainID])
            #expect((groupC["reclaimableBytes"] as? NSNumber)?.int64Value == 1_500_000)

            try DuplicatesFixture.assertOptionFlags(bundlePath: bundle.path)
        }
    }

    @Test("Duplicates --verify-hash splits collisions, reports offloaded files, and --include-perceptual adds groups")
    func duplicatesVerifyHashAndPerceptualGroups() throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-dups-hash-percep")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try DuplicatesFixture.makeHashAndPerceptualBundle(in: root)

        let hashed = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundle.path, "--verify-hash", "--direct"
        ])
        #expect(hashed.exitCode == 0, "verify-hash failed: \(hashed.stdout) \(hashed.stderr)")
        let hashJSON = try PhotosCLITestHelper.parseJSON(hashed.stdout)
        let hashGroups = try #require(hashJSON["results"] as? [[String: Any]])
        #expect(hashGroups.count == 1)
        let confirmed = try #require(hashGroups.first)
        #expect(confirmed["matchKind"] as? String == "sha256")
        let confirmedIDs = Set(
            [((confirmed["keeper"] as? [String: Any])?["id"] as? String)].compactMap { $0 }
                + DuplicatesFixture.extraIDs(confirmed)
        )
        #expect(confirmedIDs == Set([DuplicatesFixture.hashCopy1ID, DuplicatesFixture.hashCopy2ID]))
        let hashMeta = try #require(hashJSON["meta"] as? [String: Any])
        let warnings = hashMeta["warnings"] as? [String] ?? []
        let unverified = confirmed["unverifiedAssetIds"] as? [String] ?? []
        #expect(!warnings.isEmpty || unverified.contains(DuplicatesFixture.hashOffloadedID))

        let perceptual = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundle.path, "--include-perceptual", "--direct"
        ])
        #expect(perceptual.exitCode == 0, "include-perceptual failed: \(perceptual.stdout) \(perceptual.stderr)")
        let percepJSON = try PhotosCLITestHelper.parseJSON(perceptual.stdout)
        let percepGroups = try #require(percepJSON["results"] as? [[String: Any]])
        let perceptualOnly = percepGroups.filter { $0["matchKind"] as? String == "perceptual" }
        #expect(perceptualOnly.count == 1)
        let percepMemberIDs = Set(
            [((perceptualOnly[0]["keeper"] as? [String: Any])?["id"] as? String)].compactMap { $0 }
                + DuplicatesFixture.extraIDs(perceptualOnly[0])
        )
        #expect(percepMemberIDs == Set([DuplicatesFixture.percep1ID, DuplicatesFixture.percep2ID]))
    }
}

private enum DuplicatesFixture {
    static let imgPlainID = "D1000000-0000-0000-0000-000000000001"
    static let imgFavID = "D1000000-0000-0000-0000-000000000002"
    static let imgAlbumEditedID = "D1000000-0000-0000-0000-000000000003"
    static let imgSharedMirrorID = "D1000000-0000-0000-0000-000000000004"
    static let imgHiddenCopyID = "D1000000-0000-0000-0000-000000000005"
    static let imgTrashedCopyID = "D1000000-0000-0000-0000-000000000006"
    static let vidAlbumID = "D1000000-0000-0000-0000-000000000007"
    static let vidEditedID = "D1000000-0000-0000-0000-000000000008"
    static let smallPlainID = "D1000000-0000-0000-0000-000000000009"
    static let smallEditedID = "D1000000-0000-0000-0000-000000000010"
    static let synd1ID = "D1000000-0000-0000-0000-000000000011"
    static let synd2ID = "D1000000-0000-0000-0000-000000000012"
    static let zero1ID = "D1000000-0000-0000-0000-000000000013"
    static let zero2ID = "D1000000-0000-0000-0000-000000000014"

    static let hashCopy1ID = "D2000000-0000-0000-0000-000000000001"
    static let hashCopy2ID = "D2000000-0000-0000-0000-000000000002"
    static let hashDifferentID = "D2000000-0000-0000-0000-000000000003"
    static let hashOffloadedID = "D2000000-0000-0000-0000-000000000004"
    static let percep1ID = "D2000000-0000-0000-0000-000000000005"
    static let percep2ID = "D2000000-0000-0000-0000-000000000006"

    static func makeExactBundle(in root: URL, name: String, band: SyntheticPhotosSchemaBand) throws -> URL {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: name, band: band)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, "ALTER TABLE ZASSET ADD COLUMN ZBUNDLESCOPE INTEGER DEFAULT 0;")
        try seedExactAssets(handle, band: band)
        try PhotosSQLiteTestBuilder.insertUserAlbum(handle, band: band, seed: SyntheticUserAlbumSeed(
            primaryKey: 30, uuid: "D9000000-0000-0000-0000-000000000030",
            title: "Keepers", assetPrimaryKeys: [3, 7]
        ))
        try PhotosSQLiteTestBuilder.exec(handle, """
            INSERT INTO ZSHARE (Z_PK, Z_ENT, ZUUID, ZTITLE, ZTRASHEDSTATE)
            VALUES (50, \(band.collectionShareEnt), 'D9000000-0000-0000-0000-000000000050', 'Shared Set', 0);
            UPDATE ZASSET SET ZBUNDLESCOPE = 2, ZSAVEDASSETTYPE = 4, ZCOLLECTIONSHARE = 50 WHERE Z_PK = 4;
            UPDATE ZASSET SET ZBUNDLESCOPE = 3, ZSAVEDASSETTYPE = 12 WHERE Z_PK IN (11, 12);
            """)
        return bundle
    }

    private static func seedExactAssets(_ handle: OpaquePointer, band: SyntheticPhotosSchemaBand) throws {
        let seeds: [SyntheticAssetSeed] = [
            SyntheticAssetSeed(primaryKey: 1, uuid: imgPlainID, filename: "A1.HEIC", originalFilename: "A1.HEIC",
                               dateCreated: 786_700_100, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 2, uuid: imgFavID, filename: "A2.HEIC", originalFilename: "A2.HEIC",
                               dateCreated: 786_700_200, favorite: 1, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 3, uuid: imgAlbumEditedID, filename: "A3.HEIC",
                               originalFilename: "A3.HEIC", dateCreated: 786_700_300,
                               adjustmentsState: 1, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 4, uuid: imgSharedMirrorID, filename: "A4.HEIC",
                               originalFilename: "A4.HEIC", dateCreated: 786_700_400, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 5, uuid: imgHiddenCopyID, filename: "A5.HEIC", originalFilename: "A5.HEIC",
                               dateCreated: 786_700_500, hidden: 1, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 6, uuid: imgTrashedCopyID, filename: "A6.HEIC",
                               originalFilename: "A6.HEIC", dateCreated: 786_700_600,
                               trashedState: 1, originalFileSize: 4_000_000),
            SyntheticAssetSeed(primaryKey: 7, uuid: vidAlbumID, filename: "V1.MOV", originalFilename: "V1.MOV",
                               kind: 1, uti: "com.apple.quicktime-movie", width: 1920, height: 1080,
                               duration: 12.00, dateCreated: 786_700_700, originalFileSize: 9_000_000),
            SyntheticAssetSeed(primaryKey: 8, uuid: vidEditedID, filename: "V2.MOV", originalFilename: "V2.MOV",
                               kind: 1, uti: "com.apple.quicktime-movie", width: 1920, height: 1080,
                               duration: 12.05, dateCreated: 786_700_800,
                               adjustmentsState: 1, originalFileSize: 9_000_000),
            SyntheticAssetSeed(primaryKey: 9, uuid: smallPlainID, filename: "S1.JPG", originalFilename: "S1.JPG",
                               dateCreated: 786_700_100, originalFileSize: 1_500_000),
            SyntheticAssetSeed(primaryKey: 10, uuid: smallEditedID, filename: "S2.JPG", originalFilename: "S2.JPG",
                               dateCreated: 786_700_900, adjustmentsState: 1, originalFileSize: 1_500_000),
            SyntheticAssetSeed(primaryKey: 11, uuid: synd1ID, filename: "SY1.JPG", originalFilename: "SY1.JPG",
                               dateCreated: 786_700_100, originalFileSize: 3_000_000),
            SyntheticAssetSeed(primaryKey: 12, uuid: synd2ID, filename: "SY2.JPG", originalFilename: "SY2.JPG",
                               dateCreated: 786_700_200, originalFileSize: 3_000_000),
            SyntheticAssetSeed(primaryKey: 13, uuid: zero1ID, filename: "Z1.JPG", originalFilename: "Z1.JPG",
                               dateCreated: 786_700_100, originalFileSize: 0),
            SyntheticAssetSeed(primaryKey: 14, uuid: zero2ID, filename: "Z2.JPG", originalFilename: "Z2.JPG",
                               dateCreated: 786_700_200, originalFileSize: 0)
        ]
        for seed in seeds { try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: seed) }
    }

    static func makeHashAndPerceptualBundle(in root: URL) throws -> URL {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "HashPercep.photoslibrary")
        let originals = bundle.appendingPathComponent("originals/0", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 512).write(to: originals.appendingPathComponent("H1.JPG"))
        try Data(repeating: 0x41, count: 512).write(to: originals.appendingPathComponent("H2.JPG"))
        try Data(repeating: 0x42, count: 512).write(to: originals.appendingPathComponent("H3.JPG"))

        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(
            handle, "ALTER TABLE ZASSET ADD COLUMN ZDUPLICATEPERCEPTUALMATCHINGALBUM INTEGER;"
        )
        let seeds: [SyntheticAssetSeed] = [
            SyntheticAssetSeed(primaryKey: 1, uuid: hashCopy1ID, filename: "H1.JPG", originalFilename: "H1.JPG",
                               width: 64, height: 48, dateCreated: 786_800_100, originalFileSize: 512),
            SyntheticAssetSeed(primaryKey: 2, uuid: hashCopy2ID, filename: "H2.JPG", originalFilename: "H2.JPG",
                               width: 64, height: 48, dateCreated: 786_800_200, originalFileSize: 512),
            SyntheticAssetSeed(primaryKey: 3, uuid: hashDifferentID, filename: "H3.JPG", originalFilename: "H3.JPG",
                               width: 64, height: 48, dateCreated: 786_800_300, originalFileSize: 512),
            SyntheticAssetSeed(primaryKey: 4, uuid: hashOffloadedID, filename: "H4.JPG", originalFilename: "H4.JPG",
                               width: 64, height: 48, dateCreated: 786_800_400, originalFileSize: 512),
            SyntheticAssetSeed(primaryKey: 5, uuid: percep1ID, filename: "P1.JPG", originalFilename: "P1.JPG",
                               width: 4000, height: 3000, dateCreated: 786_800_500, originalFileSize: 2_100_000),
            SyntheticAssetSeed(primaryKey: 6, uuid: percep2ID, filename: "P2.JPG", originalFilename: "P2.JPG",
                               width: 4000, height: 3000, dateCreated: 786_800_600, originalFileSize: 1_900_000)
        ]
        for seed in seeds { try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: seed) }
        try PhotosSQLiteTestBuilder.exec(handle, """
            UPDATE ZASSET SET ZDUPLICATEPERCEPTUALMATCHINGALBUM = 99 WHERE Z_PK IN (1, 2);
            UPDATE ZASSET SET ZDUPLICATEPERCEPTUALMATCHINGALBUM = 88 WHERE Z_PK IN (5, 6);
            """)
        return bundle
    }

    static func assertOptionFlags(bundlePath: String) throws {
        let minBytes = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundlePath, "--min-bytes", "5000000", "--direct"
        ])
        #expect(minBytes.exitCode == 0)
        let minGroups = try #require(try PhotosCLITestHelper.parseJSON(minBytes.stdout)["results"] as? [[String: Any]])
        #expect(minGroups.count == 1)

        let limited = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundlePath, "--limit", "1", "--direct"
        ])
        #expect(limited.exitCode == 0)
        let limGroups = try #require(try PhotosCLITestHelper.parseJSON(limited.stdout)["results"] as? [[String: Any]])
        #expect(limGroups.count == 1)

        let syndicated = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundlePath, "--scope", "syndicated", "--direct"
        ])
        #expect(syndicated.exitCode == 0)
        let syndGroups = try #require(
            try PhotosCLITestHelper.parseJSON(syndicated.stdout)["results"] as? [[String: Any]]
        )
        #expect(syndGroups.count == 1)

        let withHidden = try PhotosCLITestHelper.run([
            "photos", "duplicates", "--library", bundlePath, "--include-hidden", "--direct"
        ])
        #expect(withHidden.exitCode == 0)
        let hidGroups = try #require(
            try PhotosCLITestHelper.parseJSON(withHidden.stdout)["results"] as? [[String: Any]]
        )
        let groupA = try #require(hidGroups.first { ($0["keeper"] as? [String: Any])?["id"] as? String == imgFavID })
        #expect(extraIDs(groupA).contains(imgHiddenCopyID))

        for bad in [["--min-bytes=-1"], ["--limit", "0"]] {
            let errRun = try PhotosCLITestHelper.run(
                ["photos", "duplicates", "--library", bundlePath, "--direct"] + bad
            )
            #expect(errRun.exitCode == 2)
            let errJSON = try PhotosCLITestHelper.parseJSON(errRun.stdout)
            #expect((errJSON["error"] as? [String: Any])?["code"] as? String == "invalid_query")
        }
    }

    static func extraIDs(_ group: [String: Any]) -> [String] {
        (group["extras"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
}
