import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosQueryScopeSizeAcceptanceTests {
    @Test("Query exposes scope, omitted personal scope, and originalFileSize across macOS 26 and 27 schemas")
    func queryExposesScopeIsSharedAndOriginalFileSize() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-scope-fields")
        defer { try? FileManager.default.removeItem(at: root) }

        for band in [SyntheticPhotosSchemaBand.band261, .band270] {
            let withCol = try ScopeSizeFixture.makeScopedBundle(
                in: root, name: "WithScope-\(band.modelVersion).photoslibrary", band: band, includeBundleScopeCol: true
            )
            try await ScopeSizeFixture.assertDefaultScopeFields(bundlePath: withCol.path)

            let withoutCol = try ScopeSizeFixture.makeScopedBundle(
                in: root, name: "NoScope-\(band.modelVersion).photoslibrary", band: band, includeBundleScopeCol: false
            )
            try await ScopeSizeFixture.assertDefaultScopeFields(bundlePath: withoutCol.path)
        }
    }

    @Test("Query filters by scope, shared flags, and byte bounds, and rejects conflicting or negative inputs")
    func queryFiltersScopeSharedAndSizeBounds() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-scope-filters")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ScopeSizeFixture.makeScopedBundle(
            in: root, name: "FilterScope.photoslibrary", band: .band261, includeBundleScopeCol: true
        )

        let personal = try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--scope", "personal"])
        #expect(personal == [ScopeSizeFixture.persID])
        #expect(try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--scope", "shared_album"]) == [
            ScopeSizeFixture.sharedID
        ])
        #expect(try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--scope", "syndicated"]) == [
            ScopeSizeFixture.syndID
        ])
        #expect(Set(try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--shared"])) == Set([
            ScopeSizeFixture.sharedID, ScopeSizeFixture.syndID
        ]))
        #expect(try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--no-shared"]) == [ScopeSizeFixture.persID])

        let bounded = try await ScopeSizeFixture.queryIDs(
            bundle.path, extra: ["--min-bytes", "2000000", "--max-bytes", "5000000"]
        )
        #expect(Set(bounded) == Set([ScopeSizeFixture.persID, ScopeSizeFixture.sharedID]))
        let minOnly = try await ScopeSizeFixture.queryIDs(bundle.path, extra: ["--min-bytes", "4000000"])
        #expect(minOnly == [ScopeSizeFixture.persID])

        let invalidArgs: [[String]] = [
            ["--scope", "personal", "--shared"],
            ["--scope", "shared_album", "--no-shared"],
            ["--scope", "syndicated", "--no-shared"],
            ["--min-bytes=-1"],
            ["--max-bytes=-5"],
            ["--min-bytes", "5000", "--max-bytes", "1000"]
        ]
        for args in invalidArgs {
            let run = try await PhotosCLITestHelper.run(
                ["photos", "query", "--library", bundle.path, "--direct"] + args
            )
            #expect(run.exitCode == 2, "Expected exit 2 for \(args), got \(run.exitCode)")
            let json = try PhotosCLITestHelper.parseJSON(run.stdout)
            #expect((json["error"] as? [String: Any])?["code"] as? String == "invalid_query")
        }
    }

    @Test("Query sorts by size descending with deterministic tie-breaks and cursor pagination on SQL and rich paths")
    func querySortsBySizeAndPaginatesWithCursor() async throws {
        let root = try PhotosCLITestHelper.makeTempDir(prefix: "cobble-size-sort")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try ScopeSizeFixture.makeSizeSortBundle(in: root)
        let expected = [
            ScopeSizeFixture.sizeAID, ScopeSizeFixture.sizeBID, ScopeSizeFixture.sizeCID,
            ScopeSizeFixture.sizeDID, ScopeSizeFixture.sizeNullID
        ]

        let sqlPaged = try await ScopeSizeFixture.collectPagedIDs(
            bundle.path, extra: ["--sort", "size", "--limit", "2"]
        )
        #expect(sqlPaged.ids == expected)
        #expect(sqlPaged.total == 5)
        #expect(sqlPaged.pageCount == 3)

        let richPaged = try await ScopeSizeFixture.collectPagedIDs(
            bundle.path, extra: ["--place", "Coastal", "--sort", "size", "--limit", "2"]
        )
        #expect(richPaged.ids == expected)
        #expect(richPaged.total == 5)
        #expect(richPaged.pageCount == 3)
    }
}

private enum ScopeSizeFixture {
    static let persID = "91000000-0000-0000-0000-000000000001"
    static let sharedID = "91000000-0000-0000-0000-000000000002"
    static let syndID = "91000000-0000-0000-0000-000000000003"
    static let sizeAID = "92000000-0000-0000-0000-000000000001"
    static let sizeBID = "92000000-0000-0000-0000-000000000002"
    static let sizeCID = "92000000-0000-0000-0000-000000000003"
    static let sizeDID = "92000000-0000-0000-0000-000000000004"
    static let sizeNullID = "92000000-0000-0000-0000-000000000005"

    static func makeScopedBundle(
        in root: URL, name: String, band: SyntheticPhotosSchemaBand, includeBundleScopeCol: Bool
    ) throws -> URL {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: name, band: band)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        if includeBundleScopeCol {
            try PhotosSQLiteTestBuilder.exec(handle, "ALTER TABLE ZASSET ADD COLUMN ZBUNDLESCOPE INTEGER DEFAULT 0;")
        }
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: persID, filename: "PERS.HEIC", originalFilename: "Pers.HEIC",
            dateCreated: 786_400_300, originalFileSize: 5_000_000
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 2, uuid: sharedID, filename: "SHARED.JPG", originalFilename: "Shared.JPG",
            dateCreated: 786_400_200, originalFileSize: 2_000_000
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
            primaryKey: 3, uuid: syndID, filename: "SYND.JPG", originalFilename: "Synd.JPG",
            dateCreated: 786_400_100, originalFileSize: 1_000_000
        ))
        try PhotosSQLiteTestBuilder.exec(handle, """
            INSERT INTO ZSHARE (Z_PK, Z_ENT, ZUUID, ZTITLE, ZTRASHEDSTATE)
            VALUES (50, \(band.collectionShareEnt), '91000000-0000-0000-0000-000000000050', 'Trip Share', 0);
            UPDATE ZASSET SET ZSAVEDASSETTYPE = 4, ZCOLLECTIONSHARE = 50 WHERE Z_PK = 2;
            UPDATE ZASSET SET ZSAVEDASSETTYPE = 12 WHERE Z_PK = 3;
            UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = NULL WHERE Z_PK = 3;
            """)
        if includeBundleScopeCol {
            try PhotosSQLiteTestBuilder.exec(handle, """
                UPDATE ZASSET SET ZBUNDLESCOPE = 0 WHERE Z_PK = 1;
                UPDATE ZASSET SET ZBUNDLESCOPE = 2 WHERE Z_PK = 2;
                UPDATE ZASSET SET ZBUNDLESCOPE = 3 WHERE Z_PK = 3;
                """)
        }
        return bundle
    }

    struct SizeRow {
        let rowKey: Int
        let uuid: String
        let created: Double
        let size: Int64?
    }

    struct PagedResult {
        let ids: [String]
        let total: Int
        let pageCount: Int
    }

    static func makeSizeSortBundle(in root: URL) throws -> URL {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "SizeSort.photoslibrary")
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        let seeds: [SizeRow] = [
            SizeRow(rowKey: 1, uuid: sizeAID, created: 786_500_100, size: 9_000_000),
            SizeRow(rowKey: 2, uuid: sizeBID, created: 786_500_500, size: 4_000_000),
            SizeRow(rowKey: 3, uuid: sizeCID, created: 786_500_200, size: 4_000_000),
            SizeRow(rowKey: 4, uuid: sizeDID, created: 786_500_900, size: 1_000_000),
            SizeRow(rowKey: 5, uuid: sizeNullID, created: 786_500_999, size: nil)
        ]
        let placeBlob = try SyntheticSearchAndPlaceGenerator.makePlaceArchive(placeInfos: [
            PlaceInfoSeed(name: "Harbor Pier", placeType: 8, area: 10.0),
            PlaceInfoSeed(name: "Coastal City", placeType: 4, area: 400.0)
        ])
        for row in seeds {
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: SyntheticAssetSeed(
                primaryKey: row.rowKey, uuid: row.uuid, filename: "SIZE_\(row.rowKey).JPG",
                originalFilename: "Size_\(row.rowKey).JPG",
                dateCreated: row.created, originalFileSize: row.size ?? 0
            ))
            if row.size == nil {
                try PhotosSQLiteTestBuilder.exec(
                    handle,
                    "UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = NULL WHERE Z_PK = \(row.rowKey);"
                )
            }
            try PhotosCLITestHelper.bindPlaceArchive(handle, attrPK: row.rowKey, blob: placeBlob)
        }
        return bundle
    }

    static func assertDefaultScopeFields(bundlePath: String) async throws {
        let run = try await PhotosCLITestHelper.run(["photos", "query", "--library", bundlePath, "--direct"])
        #expect(run.exitCode == 0)
        let json = try PhotosCLITestHelper.parseJSON(run.stdout)
        let items = try #require(json["results"] as? [[String: Any]])
        #expect(items.count == 3)
        let byID = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, [String: Any])? in
            guard let id = item["id"] as? String else { return nil }
            return (id, item)
        })
        let pers = try #require(byID[persID])
        #expect(pers["scope"] == nil && pers["isShared"] == nil)
        #expect((pers["originalFileSize"] as? NSNumber)?.int64Value == 5_000_000)

        let shared = try #require(byID[sharedID])
        #expect(shared["scope"] as? String == "shared_album")
        #expect(shared["isShared"] == nil)
        #expect((shared["originalFileSize"] as? NSNumber)?.int64Value == 2_000_000)

        let synd = try #require(byID[syndID])
        #expect(synd["scope"] as? String == "syndicated")
        #expect(synd["isShared"] == nil)
        #expect(synd["originalFileSize"] == nil)
    }

    static func queryIDs(_ bundlePath: String, extra: [String]) async throws -> [String] {
        let run = try await PhotosCLITestHelper.run(["photos", "query", "--library", bundlePath, "--direct"] + extra)
        #expect(run.exitCode == 0, "Query failed: \(run.stdout) \(run.stderr)")
        let json = try PhotosCLITestHelper.parseJSON(run.stdout)
        let items = try #require(json["results"] as? [[String: Any]])
        return items.compactMap { $0["id"] as? String }
    }

    static func collectPagedIDs(_ bundlePath: String, extra: [String]) async throws -> PagedResult {
        var ids: [String] = []
        var cursor: String?
        var total = 0
        var pages = 0
        while pages < 10 {
            var args = ["photos", "query", "--library", bundlePath, "--direct"] + extra
            if let cursor { args += ["--cursor", cursor] }
            let run = try await PhotosCLITestHelper.run(args)
            #expect(run.exitCode == 0, "Paged query failed: \(run.stdout) \(run.stderr)")
            let json = try PhotosCLITestHelper.parseJSON(run.stdout)
            let meta = json
            let items = try #require(json["results"] as? [[String: Any]])
            total = meta["total"] as? Int ?? total
            ids += items.compactMap { $0["id"] as? String }
            pages += 1
            cursor = meta["nextCursor"] as? String
            if cursor == nil { break }
        }
        return PagedResult(ids: ids, total: total, pageCount: pages)
    }
}
