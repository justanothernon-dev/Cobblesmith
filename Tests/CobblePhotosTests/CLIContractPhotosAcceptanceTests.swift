import CobblePhotos
import Foundation
import SmithCore
import SmithTestSupport
import SQLite3
import Testing

extension CobblePhotosSuite {
    @Suite("CLI Output Contract Photos Acceptance (S-05, S-13, S-14, S-15)")
    struct CLIContractPhotosAcceptanceTests {
        @Test("S-05, S-13, S-14 & S-15: Photos summary omits detail/leak keys, drops isShared, and hits >=30% budget")
        func photosQuerySummaryFullSystemLibraryAndByteBudget() async throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-photos-contract")
            defer { try? FileManager.default.removeItem(at: root) }
            let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
            let secondary = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Archive.photoslibrary")
            try Self.seedAssets(in: sysLib)
            try Self.seedAssets(in: secondary)

            let service = Stage2WritesSupport.makeService(
                config: config, engine: FixturePhotosLibraryEngine()
            )

            let summaryRendered = try (service.query(PhotosQueryRequest(view: .summary))).renderOutcomePage()
            #expect(summaryRendered.exitCode == 0 && summaryRendered.stderr.isEmpty)
            let summaryRoot = try #require(
                try JSONSerialization.jsonObject(with: summaryRendered.stdout) as? [String: Any]
            )
            #expect(summaryRoot["meta"] == nil && summaryRoot["dryRun"] == nil)
            #expect(summaryRoot["isSystemLibrary"] == nil && summaryRoot["libraryPath"] == nil)

            let summaryItems = try #require(summaryRoot["results"] as? [[String: Any]])
            let firstSummary = try #require(summaryItems.first)
            #expect(firstSummary["isShared"] == nil && firstSummary["scope"] == nil)
            #expect(firstSummary["uti"] == nil && firstSummary["keywords"] == nil)
            #expect(firstSummary["rating"] == nil && firstSummary["location"] == nil)
            #expect(firstSummary["isHidden"] == nil && firstSummary["burstCount"] == nil)

            // Pre-cutover legacy envelope UTF-8 bytes measured on this 4-asset System Photo Library query: 2,036 bytes.
            #expect(summaryRendered.stdout.count * 100 <= 2_036 * 70)

            let fullRendered = try (service.query(PhotosQueryRequest(view: .full))).renderOutcomePage()
            let fullRoot = try #require(
                try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any]
            )
            let firstFull = try #require((fullRoot["results"] as? [[String: Any]])?.first)
            #expect(firstFull["isShared"] == nil)
            #expect(firstFull["uti"] as? String == "public.heic")
            #expect((firstFull["keywords"] as? [String])?.contains("coast") == true)
            #expect(firstFull["location"] != nil)
        }

        @Test("S-05: Photos query on non-system library emits libraryPath without isSystemLibrary")
        func nonSystemLibraryEmitsLibraryPathOnly() throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-photos-secondary")
            defer { try? FileManager.default.removeItem(at: root) }
            let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
            let secondary = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Archive.photoslibrary")
            try Self.seedAssets(in: secondary)
            let service = Stage2WritesSupport.makeService(config: config, engine: FixturePhotosLibraryEngine())
            let secondaryReq = PhotosQueryRequest(libraryPath: secondary.path, view: .summary)
            let nonSysRendered = try service.query(secondaryReq).renderOutcomePage()
            let nonSysRoot = try #require(
                try JSONSerialization.jsonObject(with: nonSysRendered.stdout) as? [String: Any]
            )
            #expect(nonSysRoot["libraryPath"] is String && nonSysRoot["isSystemLibrary"] == nil)
        }

        @Test("Photos detail, people, and album write receipts omit false flags, empty arrays, and empty strings")
        func photosModelsOmitFalseAndEmptySentinels() throws {
            func firstResult<T: Encodable & Sendable>(_ items: [T]) throws -> [String: Any] {
                let data = try SmithRenderer.renderList(SmithPage(extras: PhotosOutcomeExtras(), results: items)).stdout
                let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                return try #require((root["results"] as? [[String: Any]])?.first)
            }

            let detailSummary = try firstResult([PhotoAssetDetail(
                id: "ASSET-1", filename: "IMG_0001.JPG", mediaKind: "image", uti: "public.jpeg",
                keywords: ["beach"], rating: 4, location: PhotoCoordinate(latitude: 37.7, longitude: -122.4),
                view: .summary
            )])
            #expect(detailSummary["uti"] == nil && detailSummary["keywords"] == nil && detailSummary["rating"] == nil)
            #expect(detailSummary["location"] == nil && detailSummary["isFavorite"] == nil)
            #expect(detailSummary["isHidden"] == nil && detailSummary["isEdited"] == nil)
            #expect(detailSummary["albums"] == nil && detailSummary["persons"] == nil)
            #expect(detailSummary["resources"] == nil)

            let emptyDetail = try firstResult([PhotoAssetDetail(
                id: "ASSET-EMPTY", filename: "IMG_0099.HEIC", originalFilename: "",
                mediaKind: "image", timezoneName: "", title: "", caption: "", view: .summary
            )])
            #expect(emptyDetail["originalFilename"] == nil && emptyDetail["title"] == nil)
            #expect(emptyDetail["caption"] == nil && emptyDetail["timezoneName"] == nil)

            let personObj = try firstResult([PhotoPersonInfo(
                id: "P-1", displayName: "Unknown", fullName: "", detectionKind: .dog, assetCount: 3, isNamed: false
            )])
            #expect(personObj["isFavorite"] == nil && personObj["fullName"] == nil)
            #expect(personObj["isNamed"] as? Bool == false)

            let albumObj = try firstResult([PhotoAlbumWriteReceipt(action: "create", id: "ALB-1", title: "Summer")])
            #expect(albumObj["dryRun"] == nil && albumObj["addedIds"] == nil && albumObj["removedIds"] == nil)
        }

        private static func seedAssets(in bundle: URL) throws {
            let dbPath = bundle.appendingPathComponent("database/Photos.sqlite").path
            let handle = try PhotosSQLiteTestBuilder.openReadWrite(path: dbPath)
            defer { sqlite3_close(handle) }
            for idx in 1...4 {
                try PhotosSQLiteTestBuilder.insertAsset(
                    handle,
                    band: .band261,
                    seed: SyntheticAssetSeed(
                        primaryKey: idx,
                        uuid: "90000000-0000-0000-0000-00000000000\(idx)",
                        filename: "IMG_000\(idx).HEIC",
                        originalFilename: "Coast_0\(idx).HEIC",
                        dateCreated: 786_240_000 + Double(idx * 60),
                        latitude: 37.7749,
                        longitude: -122.4194,
                        title: "Coastline \(idx)",
                        caption: "Golden hour frame",
                        keywords: ["coast", "sunset"],
                        rating: 4
                    )
                )
            }
        }
    }
}
