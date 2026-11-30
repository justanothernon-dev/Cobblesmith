import Foundation
import GrannyPhotos
import SQLite3
import Testing

extension GrannyPhotosSuite {
    @Suite("Photos duplicates audit edge cases")
    struct PhotosDuplicatesUnitTests {
        init() async throws { try await GrannyPhotosSuite.awaitCIHeadroom() }

        @Test("Keeper uses added date and uppercase UUID after Album and edit priority")
        func keeperPriority() throws {
            try withLibrary { bundle, handle in
                for key in 1...5 { try insertAsset(key, in: handle) }
                try PhotosSQLiteTestBuilder.exec(handle, """
                    UPDATE ZASSET SET ZADDEDDATE = NULL WHERE Z_PK = 1;
                    UPDATE ZASSET SET ZADDEDDATE = 3 WHERE Z_PK IN (2, 3);
                    UPDATE ZASSET SET ZUUID = lower(ZUUID), ZDATECREATED = 500 WHERE Z_PK = 2;
                    UPDATE ZASSET SET ZADDEDDATE = 2 WHERE Z_PK IN (4, 5);
                    UPDATE ZASSET SET ZADJUSTMENTSSTATE = 1 WHERE Z_PK = 5;
                    """)
                for (key, assets, kind, trashed) in [(1, [2, 3, 4], 2, 0), (2, [1, 5], 2, 1), (3, [5], 3, 0)] {
                    let seed = SyntheticUserAlbumSeed(
                        primaryKey: key, uuid: assetID(key), title: "Album \(key)",
                        kind: kind, trashedState: trashed, assetPrimaryKeys: assets
                    )
                    try PhotosSQLiteTestBuilder.insertUserAlbum(handle, band: .band261, seed: seed)
                }
                // A favorite in a trashed Album wins first, followed by the live user Album members.
                try PhotosSQLiteTestBuilder.exec(handle, "UPDATE ZASSET SET ZFAVORITE = 1 WHERE Z_PK = 1;")
                let group = try #require(try groups(in: bundle).first)
                #expect(group.keeper.id == assetID(1))
                #expect(group.extras.map(\.id) == [4, 2, 3, 5].map(assetID))

                try PhotosSQLiteTestBuilder.exec(handle, """
                    UPDATE ZASSET SET ZFAVORITE = 0 WHERE Z_PK = 1;
                    UPDATE ZASSET SET ZADDEDDATE = NULL WHERE Z_PK = 4;
                    """)
                let byDate = try #require(try groups(in: bundle).first)
                #expect(byDate.keeper.id == assetID(2))
                #expect(byDate.extras.map(\.id) == [3, 4, 5, 1].map(assetID))
            }
        }

        @Test("Video tolerance includes the boundary without chaining longer spans")
        func videoTolerance() throws {
            try withLibrary { bundle, handle in
                for (offset, duration) in [12.05, 12.15, 12.24, 20.0, 20.101].enumerated() {
                    try insertAsset(offset + 1, kind: 1, duration: duration, in: handle)
                }
                let matches = try groups(in: bundle)
                #expect(matches.count == 1)
                let match = try #require(matches.first)
                #expect(match.keeper.id == assetID(1))
                #expect(match.extras.map(\.id) == [assetID(2)])
            }
        }

        @Test("Absent perceptual column leaves exact matching available")
        func missingPerceptualColumn() throws {
            try withLibrary { bundle, handle in
                for key in 1...2 { try insertAsset(key, in: handle) }
                let matches = try PhotosService().duplicates(.init(libraryPath: bundle.path, includePerceptual: true))
                    .results
                #expect(matches.count == 1)
                #expect(matches.first?.matchKind == .exact)
            }
        }

        @Test("Hash verification excludes symlinks outside originals")
        func symlinkEscape() throws {
            try withLibrary { bundle, handle in
                for key in 1...3 { try insertAsset(key, in: handle) }
                let fileManager = FileManager.default
                let originals = bundle.appendingPathComponent("originals/0")
                try fileManager.createDirectory(at: originals, withIntermediateDirectories: true)
                let outside = bundle.appendingPathComponent("outside.jpg")
                let data = Data([1, 2, 3, 4])
                try data.write(to: outside)
                for key in 1...2 { try data.write(to: originals.appendingPathComponent("\(key).jpg")) }
                let link = originals.appendingPathComponent("3.jpg")
                try fileManager.createSymbolicLink(at: link, withDestinationURL: outside)

                let result = try PhotosService().duplicates(.init(libraryPath: bundle.path, verifyHash: true))
                #expect(result.results.count == 1)
                let match = try #require(result.results.first)
                #expect(match.matchKind == .sha256)
                #expect(match.keeper.id == assetID(1))
                #expect(match.extras.map(\.id) == [assetID(2)])
                #expect(result.meta.warnings.contains { $0.contains(assetID(3)) })
            }
        }

        @Test("CLI preserves total bytes before limiting and validates negative option values")
        func totalsAndBounds() throws {
            try withLibrary { bundle, handle in
                for key in 1...4 { try insertAsset(key, in: handle) }
                try PhotosSQLiteTestBuilder.exec(handle, """
                    UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = 8 WHERE Z_PK IN (3, 4);
                    """)
                let arguments = ["photos", "duplicates", "--library", bundle.path, "--direct"]
                let limited = try PhotosCLITestHelper.run(arguments + ["--limit", "1"])
                try #require(limited.exitCode == 0)
                let json = try PhotosCLITestHelper.parseJSON(limited.stdout)
                let meta = try #require(json["meta"] as? [String: Any])
                let matches = try #require(json["results"] as? [[String: Any]])
                #expect(matches.count == 1)
                #expect(meta["total"] as? Int == 2)
                #expect(meta["totalReclaimableBytes"] as? Int == 12)
                let group = try #require(matches.first)
                #expect((group["keeper"] as? [String: Any])?["isShared"] as? Bool == false)
                let extras = try #require(group["extras"] as? [[String: Any]])
                #expect(extras.first?["isShared"] as? Bool == false)

                for flag in ["--min-bytes", "--limit"] {
                    let invalid = try PhotosCLITestHelper.run(["photos", "duplicates", flag, "-1"])
                    #expect(invalid.exitCode == 2)
                    let error = try PhotosCLITestHelper.parseJSON(invalid.stdout)["error"] as? [String: Any]
                    #expect(error?["code"] as? String == "invalid_query")
                }
            }
        }

        @Test("Perceptual groups exclude assets already covered by exact matches without double-counting")
        func perceptualExcludesCoveredExactAssets() throws {
            try withLibrary { bundle, handle in
                try PhotosSQLiteTestBuilder.exec(
                    handle, "ALTER TABLE ZASSET ADD COLUMN ZDUPLICATEPERCEPTUALMATCHINGALBUM INTEGER;"
                )
                for key in 1...4 { try insertAsset(key, in: handle) }
                try PhotosSQLiteTestBuilder.exec(handle, """
                    UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = 100 WHERE Z_PK IN (1, 2);
                    UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = 200 WHERE Z_PK = 3;
                    UPDATE ZADDITIONALASSETATTRIBUTES SET ZORIGINALFILESIZE = 300 WHERE Z_PK = 4;
                    UPDATE ZASSET SET ZDUPLICATEPERCEPTUALMATCHINGALBUM = 55 WHERE Z_PK IN (1, 2, 3, 4);
                    """)
                let out = try PhotosService().duplicates(.init(libraryPath: bundle.path, includePerceptual: true))
                #expect(out.results.count == 2)
                let perceptual = try #require(out.results.first { $0.matchKind == .perceptual })
                let percepIDs = Set([perceptual.keeper.id] + perceptual.extras.map(\.id))
                #expect(percepIDs == Set([assetID(3), assetID(4)]))
                #expect(out.meta.totalReclaimableBytes == 400)
            }
        }

        private func withLibrary(_ body: (URL, OpaquePointer) throws -> Void) throws {
            let root = try PhotosCLITestHelper.makeTempDir(prefix: "granny-duplicates-unit")
            defer { try? FileManager.default.removeItem(at: root) }
            let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root)
            let handle = try PhotosSQLiteTestBuilder.openReadWrite(
                path: bundle.appendingPathComponent("database/Photos.sqlite").path
            )
            defer { sqlite3_close(handle) }
            try body(bundle, handle)
        }

        private func insertAsset(_ key: Int, kind: Int = 0, duration: Double = 0, in handle: OpaquePointer) throws {
            let filename = "\(key).jpg"
            let seed = SyntheticAssetSeed(
                primaryKey: key, uuid: assetID(key), filename: filename, originalFilename: filename,
                kind: kind, duration: duration, originalFileSize: 4
            )
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band261, seed: seed)
        }

        private func assetID(_ key: Int) -> String { "D3000000-0000-0000-0000-00000000000\(key)" }

        private func groups(in bundle: URL) throws -> [PhotoDuplicateGroup] {
            try PhotosService().duplicates(.init(libraryPath: bundle.path)).results
        }
    }
}
