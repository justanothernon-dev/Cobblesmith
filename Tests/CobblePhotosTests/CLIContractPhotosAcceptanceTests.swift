import CobblePhotos
import Foundation
import SmithCore
import SmithTestSupport
import SQLite3
import Testing

extension CobblePhotosSuite {
    @Suite("CLI Output Contract Photos Acceptance (S-05, S-13, S-14, S-15)")
    struct CLIContractPhotosAcceptanceTests {
        @Test("S-05, S-13, S-14 & S-15: Photos list emits compact trimmed items without legacy keys or --view")
        func photosListCompactOutputAndByteBudget() throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-photos-contract")
            defer { try? FileManager.default.removeItem(at: root) }
            let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root, band: .band270)
            try Self.seedAssets(in: sysLib)

            let service = Stage2WritesSupport.makeService(
                config: config, engine: FixturePhotosLibraryEngine()
            )

            let listRendered = try service.list().renderOutcomePage()
            #expect(listRendered.exitCode == 0 && listRendered.stderr.isEmpty)
            let listRoot = try #require(
                JSONSerialization.jsonObject(with: listRendered.stdout) as? [String: Any]
            )
            #expect(listRoot["meta"] == nil && listRoot["dryRun"] == nil)
            #expect(listRoot["isSystemLibrary"] == nil && listRoot["libraryPath"] == nil)

            let listItems = try #require(listRoot["results"] as? [[String: Any]])
            let first = try #require(listItems.first)
            #expect(first["filename"] == nil)
            #expect(first["originalFilename"] as? String == "Coast_04.HEIC")
            #expect(first["originalFileSize"] == nil)
            #expect((first["sizeBytes"] as? NSNumber)?.int64Value == 1_048_576)
            #expect(first["width"] == nil && first["height"] == nil && first["dimensions"] == nil)
            #expect(first["duration"] == nil && first["durationSeconds"] == nil)
            #expect(first["isShared"] == nil && first["scope"] == nil)
            #expect(first["uti"] == nil && first["keywords"] == nil)
            #expect(first["rating"] == nil && first["location"] == nil)
            #expect(first["isHidden"] == nil && first["burstCount"] == nil)

            // Pre-cutover legacy envelope UTF-8 bytes measured on this 4-asset query: 2,036 bytes.
            #expect(listRendered.stdout.count * 100 <= 2_036 * 70)

            let enrichedRendered = try service.list(PhotosQueryRequest(includeSearchLabels: true)).renderOutcomePage()
            let enrichedRoot = try #require(
                JSONSerialization.jsonObject(with: enrichedRendered.stdout) as? [String: Any]
            )
            let firstEnriched = try #require((enrichedRoot["results"] as? [[String: Any]])?.first)
            #expect((firstEnriched["keywords"] as? [String])?.contains("coast") == true)
        }

        @Test("S-05: Photos get omits total:1 and emits compact dimensions, sizeBytes, and availability fields")
        func photosGetOmitsTotalAndEmitsTrimmedDetail() throws {
            let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-photos-get-contract")
            defer { try? FileManager.default.removeItem(at: root) }
            let (sysLib, config) = try Stage2WritesSupport.makeSystemLibrary(in: root, band: .band270)
            try Self.seedAssets(in: sysLib)

            let service = Stage2WritesSupport.makeService(config: config, engine: FixturePhotosLibraryEngine())
            let rendered = try service.get(id: "90000000-0000-0000-0000-000000000001").renderOutcomePage()
            let rootObj = try #require(JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any])
            #expect(rootObj["total"] == nil)
            let detail = try #require((rootObj["results"] as? [[String: Any]])?.first)
            #expect(detail["filename"] == nil)
            #expect(detail["originalFilename"] as? String == "Coast_01.HEIC")
            #expect(detail["width"] == nil && detail["height"] == nil)
            #expect(detail["dimensions"] as? String == "4032x3024")
            #expect(detail["originalFileSize"] == nil)
            #expect((detail["sizeBytes"] as? NSNumber)?.int64Value == 1_048_576)
            #expect(detail["duration"] == nil && detail["durationSeconds"] == nil)
            #expect(detail["timezoneOffsetSeconds"] == nil)
            #expect(detail["orientation"] == nil)
            #expect(detail["resources"] == nil)
            #expect(detail["rating"] as? Int == 4)
        }

        @Test("S-05: removed Photos subcommands and flags are rejected as usage errors", arguments: [
            ["photos", "duplicates"],
            ["photos", "libraries"],
            ["photos", "query"],
            ["photos", "albums"],
            ["photos", "edit", "72000000-0000-0000-0000-000000000001", "--favorite"],
            ["photos", "list", "--view", "full"],
            ["photos", "list", "--library", "/tmp/Other.photoslibrary"],
            ["photos", "list", "--all"],
            ["photos", "list", "--shared"],
            ["photos", "get", "72000000-0000-0000-0000-000000000001", "--view", "summary"],
            ["photos", "people", "--export-crops", "/tmp/crops"],
            ["photos", "people", "--include-unnamed"],
            ["photos", "people", "--unnamed-only"],
            ["photos", "import", "frame.jpg", "--dry-run"],
            ["photos", "update", "72000000-0000-0000-0000-000000000001", "--favorite", "--dry-run"],
            ["photos", "update", "72000000-0000-0000-0000-000000000001", "--title", "Legacy"],
            ["photos", "update", "72000000-0000-0000-0000-000000000001", "--clear-location"],
            ["photos", "update", "72000000-0000-0000-0000-000000000001", "--clear-caption"],
            ["photos", "update", "72000000-0000-0000-0000-000000000001", "--clear-keywords"],
            ["photos", "album", "list", "--view", "full"],
            ["photos", "album", "create", "Review", "--dry-run"],
            ["photos", "album", "add", "Review", "72000000-0000-0000-0000-000000000001", "--dry-run"],
            ["photos", "album", "remove", "Review", "72000000-0000-0000-0000-000000000001", "--dry-run"]
        ])
        func removedSubcommandsAndFlagsAreUsageErrors(arguments: [String]) async throws {
            let cobble = try await TestCLI.buildIfMissing()
            let run = try await TestProcess.run(executable: cobble, arguments: arguments, standardInput: .nullDevice)
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "\(run.stdout)\(run.stderr)")
        }

        private static func seedAssets(in bundle: URL) throws {
            let dbPath = bundle.appendingPathComponent("database/Photos.sqlite").path
            let handle = try PhotosSQLiteTestBuilder.openReadWrite(path: dbPath)
            defer { sqlite3_close(handle) }
            for idx in 1...4 {
                try PhotosSQLiteTestBuilder.insertAsset(
                    handle,
                    band: .band270,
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
