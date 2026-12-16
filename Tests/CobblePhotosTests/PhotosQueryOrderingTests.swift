import Foundation
@testable import CobblePhotos
import Testing

extension CobblePhotosSuite.PhotosSchemaResolverTests {
    @Test("Asset summaries encode originalFilename without filename and omit default/list-trimmed keys")
    func assetSummaryOmitsDefaultKeys() async throws {
        try await withAsyncLibrary { bundle, database, _ in
            try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                primaryKey: 1, uuid: "ASSET-1", filename: "uuid-name.jpg", originalFilename: "frame.jpg"
            ))
            try PhotosSQLiteTestBuilder.exec(
                database, "UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = NULL;"
            )
            let page = try await listJSON(bundle, [])
            let asset = try #require((page["results"] as? [[String: Any]])?.first)
            #expect(asset["id"] as? String == "ASSET-1")
            #expect(asset["originalFilename"] as? String == "frame.jpg")
            #expect(asset["mediaKind"] as? String == "image")
            for absent in ["filename", "scope", "sizeBytes", "originalFileSize", "width", "height", "dimensions",
                           "duration", "durationSeconds", "subtypes", "keywords",
                           "isFavorite", "isHidden", "isEdited", "isBurst"] {
                #expect(asset[absent] == nil, "\(absent) should be omitted")
            }
        }
    }

    @Test("Scope signals classify independently across supported Photos models",
          arguments: [SyntheticPhotosSchemaBand.band261, .band270])
    func independentScopeSignals(band: SyntheticPhotosSchemaBand) async throws {
        try await withAsyncLibrary(band: band) { bundle, database, _ in
            for index in 1...6 {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: band, seed: .init(
                    primaryKey: index, uuid: "ASSET-\(index)", filename: "frame.jpg", originalFilename: "frame.jpg"
                ))
            }
            try PhotosSQLiteTestBuilder.exec(database, """
                UPDATE ZASSET SET ZCOLLECTIONSHARE = 0, ZSAVEDASSETTYPE = 12 WHERE Z_PK = 2;
                UPDATE ZASSET SET ZSAVEDASSETTYPE = 4 WHERE Z_PK = 3;
                UPDATE ZASSET SET ZSAVEDASSETTYPE = 12 WHERE Z_PK = 4;
                """)
            if band.isMacOS27OrNewer {
                try PhotosSQLiteTestBuilder.exec(database, """
                    ALTER TABLE ZASSET ADD COLUMN ZBUNDLESCOPE INTEGER;
                    UPDATE ZASSET SET ZBUNDLESCOPE = 2 WHERE Z_PK = 5;
                    UPDATE ZASSET SET ZBUNDLESCOPE = 3 WHERE Z_PK = 6;
                    """)
            }
            let page = try await listJSON(bundle, [])
            let assets = try #require(page["results"] as? [[String: Any]])
            let expected = band.isMacOS27OrNewer
                ? ["personal", "shared_album", "shared_album", "syndicated", "shared_album", "syndicated"]
                : ["personal", "shared_album", "shared_album", "syndicated", "personal", "personal"]
            #expect(assets.map { $0["scope"] as? String ?? "personal" } == expected)
        }
    }

    @Test("Size cursors keep integer precision and follow SQLite date and UUID ordering")
    func exactSizeCursorOrdering() async throws {
        try await withAsyncLibrary { bundle, database, _ in
            let ids = ["a", "B", "C", "D", "E", "F", "7"].map { "\($0)0000000-0000-0000-0000-000000000000" }
            let archive = try SyntheticSearchAndPlaceGenerator.makePlaceArchive(placeInfos: [
                PlaceInfoSeed(name: "Coastal City", placeType: 4, area: 400)
            ])
            for (offset, id) in ids.enumerated() {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                    primaryKey: offset + 1, uuid: id, filename: "frame.jpg", originalFilename: "frame.jpg",
                    latitude: 1, longitude: 1, originalFileSize: 9_007_199_254_740_992
                ))
                try PhotosCLITestHelper.bindPlaceArchive(database, attrPK: offset + 1, blob: archive)
            }
            try SyntheticSearchAndPlaceGenerator.createPSISearchDatabase(in: bundle, entries: ids.map {
                PSIEntry(assetUUID: $0, category: 1500, text: "Sailboat")
            })
            try PhotosSQLiteTestBuilder.exec(database, """
                UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = ZORIGINALFILESIZE + 1 WHERE Z_PK = 3;
                UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = 0 WHERE Z_PK = 5;
                UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = NULL WHERE Z_PK IN (6, 7);
                UPDATE ZASSET SET ZDATECREATED = NULL WHERE Z_PK IN (4, 7);
                """)
            let filters = [[], ["--near", "1,1", "--radius-km", "1"], ["--text", "Coastal"], ["--label", "sailboat"]]
            for extra in filters {
                try await assertSizePages(bundle, filters: extra)
            }
            let bounded = try await listJSON(bundle, ["--max-bytes", "0"])
            let assets = try #require(bounded["results"] as? [[String: Any]])
            #expect(assets.compactMap { $0["id"] as? String } == [ids[4]])
        }
    }

    private func assertSizePages(_ bundle: URL, filters: [String]) async throws {
        var cursorArguments: [String] = []
        let expected = ["C", "B", "A", "D", "E", "F", "7"].map { "\($0)0000000-0000-0000-0000-000000000000" }
        for (index, id) in expected.enumerated() {
            let page = try await listJSON(bundle, ["--sort", "size", "--limit", "1"] + filters + cursorArguments)
            let assets = try #require(page["results"] as? [[String: Any]])
            #expect(assets.compactMap { $0["id"] as? String } == [id])
            #expect(page["total"] as? Int == expected.count)
            if index < expected.count - 1 {
                cursorArguments = ["--cursor", try #require(page["nextCursor"] as? String)]
            } else {
                #expect(page["nextCursor"] == nil)
            }
        }
    }

    @Test("Legacy date cursors work and invalid cursors and negative bounds return typed usage errors")
    func cursorAndBoundsErrors() async throws {
        try await withAsyncLibrary { bundle, database, _ in
            for (offset, id) in ["A", "B"].enumerated() {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                    primaryKey: offset + 1, uuid: id, filename: "frame.jpg", originalFilename: "frame.jpg"
                ))
            }
            let legacy = Data(#"{"date":786240000,"uuid":"A"}"#.utf8).base64EncodedString()
            let page = try await listJSON(bundle, ["--cursor", legacy])
            let assets = try #require(page["results"] as? [[String: Any]])
            #expect(assets.compactMap { $0["id"] as? String } == ["B"])
            let size = Data(#"{"sort":"size","size":4,"uuid":"A"}"#.utf8).base64EncodedString()
            for args in [["--sort", "size", "--cursor", legacy], ["--cursor", size], ["--cursor", "invalid"]] {
                try await assertListError(bundle, args, code: "invalid_cursor")
            }
            let incomplete = Data(#"{"sort":"size","uuid":"A"}"#.utf8).base64EncodedString()
            try await assertListError(bundle, ["--sort", "size", "--cursor", incomplete], code: "invalid_cursor")
            try await assertListError(bundle, ["--min-bytes", "-1"], code: "invalid_query")
        }
    }

    private func listJSON(_ bundle: URL, _ arguments: [String]) async throws -> [String: Any] {
        let run = try await PhotosCLITestHelper.run(
            ["photos", "list", "--direct"] + arguments, systemLibrary: bundle
        )
        #expect(run.exitCode == 0, "\(run.stdout) \(run.stderr)")
        return try PhotosCLITestHelper.parseJSON(run.stdout)
    }

    private func assertListError(_ bundle: URL, _ arguments: [String], code: String) async throws {
        let run = try await PhotosCLITestHelper.run(
            ["photos", "list", "--direct"] + arguments, systemLibrary: bundle
        )
        #expect(run.exitCode == 2)
        let json = try PhotosCLITestHelper.parseJSON(run.stdout)
        #expect((json["error"] as? [String: Any])?["code"] as? String == code)
    }
}
