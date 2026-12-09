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
            let summaryString = String(data: summaryRendered.stdout, encoding: .utf8) ?? ""
            #expect(try await JSONSchemaChecker.violations(
                response: summaryString, command: ["photos", "query"], view: .summary
            ).isEmpty)

            let fullRendered = try (service.query(PhotosQueryRequest(view: .full))).renderOutcomePage()
            let fullRoot = try #require(
                try JSONSerialization.jsonObject(with: fullRendered.stdout) as? [String: Any]
            )
            let firstFull = try #require((fullRoot["results"] as? [[String: Any]])?.first)
            #expect(firstFull["isShared"] == nil)
            #expect(firstFull["uti"] as? String == "public.heic")
            #expect((firstFull["keywords"] as? [String])?.contains("coast") == true)
            #expect(firstFull["location"] != nil)
            let fullString = String(data: fullRendered.stdout, encoding: .utf8) ?? ""
            #expect(try await JSONSchemaChecker.violations(
                response: fullString, command: ["photos", "query"], view: .full
            ).isEmpty)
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

        @Test("S-05: removed Photos subcommands and flags are rejected as usage errors", arguments: [
            ["photos", "duplicates"],
            ["photos", "people", "--export-crops", "/tmp/crops"],
            ["photos", "libraries", "--search-root", "/tmp"],
            ["photos", "import", "frame.jpg", "--dry-run"],
            ["photos", "edit", "72000000-0000-0000-0000-000000000001", "--favorite", "--dry-run"],
            ["photos", "edit", "72000000-0000-0000-0000-000000000001", "--title", "Legacy"],
            ["photos", "album", "create", "Review", "--dry-run"],
            ["photos", "album", "add", "Review", "72000000-0000-0000-0000-000000000001", "--dry-run"],
            ["photos", "album", "remove", "Review", "72000000-0000-0000-0000-000000000001", "--dry-run"]
        ])
        func removedSubcommandsAndFlagsAreUsageErrors(arguments: [String]) async throws {
            let cobble = try await TestCLI.buildIfMissing()
            let run = try await TestProcess.run(executable: cobble, arguments: arguments, standardInput: .nullDevice)
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "\(run.stdout)\(run.stderr)")
            let removed = try #require(arguments.first {
                ["duplicates", "--export-crops", "--search-root", "--dry-run", "--title"].contains($0)
            })
            #expect(run.stdout.contains(removed) || run.stderr.contains(removed), "\(run.stdout)\(run.stderr)")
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
