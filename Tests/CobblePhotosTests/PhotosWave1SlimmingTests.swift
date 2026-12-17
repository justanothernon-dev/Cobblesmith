@testable import cobble
@testable import CobblePhotos
import Foundation
import SmithCore
import SQLite3
import Testing

@Suite("Photos Wave 1 CLI Surface, JSON Payload Trims, and Skill Recipe Drift")
struct PhotosWave1SlimmingTests {
    @Test("Every fenced and inline cobble snippet in skills/photos/SKILL.md parses cleanly through Cobble.parseAsRoot")
    func skillRecipesParseWithoutDrift() throws {
        let skillURL = PhotosCLITestHelper.repoRoot.appendingPathComponent("skills/photos/SKILL.md")
        let markdown = try String(contentsOf: skillURL, encoding: .utf8)
        let commands = Self.extractCobbleCommands(from: markdown)
        #expect(commands.count >= 20, "Expected both fenced and inline cobble commands in skills/photos/SKILL.md")
        #expect(commands.contains { $0.hasPrefix("cobble classify --photo-id ") })
        #expect(commands.contains { $0.hasPrefix("cobble photos score --labels ") })
        #expect(commands.contains("cobble authorize"))
        for command in commands {
            let tokens = Self.shellTokens(command)
            #expect(tokens.first == "cobble", "Unexpected recipe prefix: \(command)")
            let args = Array(tokens.dropFirst())
            #expect(!args.isEmpty, "Empty command snippet: \(command)")
            do {
                _ = try Cobble.parseAsRoot(args)
            } catch {
                Issue.record("skills/photos/SKILL.md command failed to parse: `\(command)` -> \(error)")
            }
        }
    }

    @Test("Photos CLI exposes exactly 8 top-level subcommands and 11 leaf commands with zero --view or libraries")
    func cliSurfaceCountsMatchLockedSpec() {
        let topLevel = PhotosCLI.configuration.subcommands.map { $0._commandName }
        #expect(topLevel == ["list", "get", "people", "export", "score", "import", "update", "album"])
        let albumSubs = PhotosCLI.Album.configuration.subcommands.map { $0._commandName }
        #expect(albumSubs == ["list", "create", "add", "remove"])
        let leafCount = PhotosCLI.configuration.subcommands.reduce(0) { count, sub in
            count + max(1, sub.configuration.subcommands.count)
        }
        #expect(leafCount == 11)
    }

    @Test("photos update supports repeatable --clear location|caption|keywords|rating and rejects conflicts")
    func updateRepeatableClearFlags() async throws {
        let parsed = try Cobble.parseAsRoot([
            "photos", "update", "01234567-89AB-4CDE-8FAB-0123456789AB",
            "--clear", "location", "--clear", "caption", "--clear", "keywords", "--clear", "rating"
        ])
        let command = try #require(parsed as? PhotosCLI.Update)
        #expect(command.clear == [.location, .caption, .keywords, .rating])

        #expect(throws: SmithError.self) {
            _ = try PhotoEditPatch(rating: 3, clearRating: true)
        }

        let root = try Stage2WritesSupport.makeTempDir(prefix: "cobble-clear-rating")
        defer { try? FileManager.default.removeItem(at: root) }
        let (_, config) = try Stage2WritesSupport.makeSystemLibrary(in: root)
        let assetID = "72000000-0000-0000-0000-000000000099"
        let engine = FixturePhotosLibraryEngine(assets: [
            PhotoEngineAssetRecord(id: assetID, snapshot: PhotoEditableSnapshot(
                isFavorite: false, isHidden: false, creationDate: nil,
                location: PhotoCoordinate(latitude: 1, longitude: 2),
                caption: "Old caption", rating: 4, keywords: ["old"]
            ))
        ])
        let service = PhotosService(discoveryConfig: config, libraryEngine: engine)
        let receipt = try await service.editAssets(
            ids: [assetID],
            patch: try PhotoEditPatch(clearLocation: true, clearCaption: true, clearRating: true, clearKeywords: true)
        )
        let item = try #require(receipt.results.first)
        #expect(Set(item.changedFields) == ["location", "caption", "rating", "keywords"])
        #expect(item.after.location == nil && item.after.caption == nil)
        #expect(item.after.rating == nil && item.after.keywords.isEmpty)
    }

    @Test("Locked JSON payload trims apply to still images, videos, empty EXIF, orientation, rating, and availability")
    func lockedJSONPayloadTrims() throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "cobble-payload-trims")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Self.seedTrimFixture(in: root)
        let service = PhotosService(systemLibraryURL: library)
        try Self.assertTrimmedListPayload(service: service)
        try Self.assertTrimmedGetPayloads(service: service)
    }

    @Test("photos score pages via cobble photos list --cursor instead of uncapped --all")
    func photosScorePagesWithCursor() async throws {
        let parsed = try Cobble.parseAsRoot(["photos", "score", "--labels", "receipt,invoice", "--since", "30d"])
        let command = try #require(parsed as? PhotosScore)
        var calls: [[String]] = []
        let ids = try await command.resolveAssetIDs { args in
            calls.append(args)
            if !args.contains("--cursor") {
                return PermissionHostOneShotResult(
                    exitCode: 0,
                    stdout: Data(#"{"nextCursor":"c1","results":[{"id":"ASSET-1"},{"id":"ASSET-2"}]}"#.utf8),
                    stderr: Data()
                )
            }
            return PermissionHostOneShotResult(
                exitCode: 0,
                stdout: Data(#"{"results":[{"id":"ASSET-3"}]}"#.utf8),
                stderr: Data()
            )
        }
        #expect(ids == ["ASSET-1", "ASSET-2", "ASSET-3"])
        #expect(calls.count == 2)
        #expect(calls.allSatisfy {
            $0.prefix(2) == ["photos", "list"] && !$0.contains("--all") && !$0.contains("--view")
        })
        #expect(calls[0].contains("--limit") && !calls[0].contains("--cursor"))
        #expect(calls[1].contains("--cursor") && calls[1].contains("c1"))
    }

    @Test("Compact single-asset get (--compact) returns list summary shape without faces, EXIF, labels, or comments")
    func compactGetSkipsHeavyDetailFieldsForSearchHydration() async throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "cobble-compact-get")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try Self.seedTrimFixture(in: root)
        try SyntheticSearchAndPlaceGenerator.createPSISearchDatabase(in: library, entries: [
            PSIEntry(assetUUID: Self.videoID, category: 1203, text: "LIVE TEXT RECEIPT")
        ])

        let run = try await PhotosCLITestHelper.run(
            ["photos", "get", Self.videoID, "--compact", "--direct"], systemLibrary: library
        )
        #expect(run.exitCode == 0, "\(run.stdout) \(run.stderr)")
        let json = try PhotosCLITestHelper.parseJSON(run.stdout)
        #expect(json["total"] == nil && json["warnings"] == nil)
        let item = try #require((json["results"] as? [[String: Any]])?.first)
        #expect(item["id"] as? String == Self.videoID)
        #expect(item["originalFilename"] as? String == "22222222.MOV")
        #expect(item["durationSeconds"] as? Double == 12.4)
        #expect((item["sizeBytes"] as? NSNumber)?.int64Value == 9_876_543)
        for heavy in ["persons", "searchLabels", "exif", "sharedComments", "burstMemberIds",
                      "place", "originalAvailability", "dimensions", "width", "height", "filename"] {
            #expect(item[heavy] == nil, "Compact hydration should omit \(heavy)")
        }

        let service = PhotosService(systemLibraryURL: library)
        #expect(throws: SmithError.self) { _ = try service.getSummary(id: "00000000-0000-0000-0000-000000000000") }
    }

    @Test("photos update validates patch conflicts, rating range, and non-empty edits locally before host handoff",
          arguments: [
              ["photos", "update", "fake", "--clear", "rating", "--rating", "3"],
              ["photos", "update", "fake", "--clear", "caption", "--caption", "hi"],
              ["photos", "update", "fake", "--clear", "location", "--location", "0,0"],
              ["photos", "update", "fake", "--rating", "9"],
              ["photos", "update", "fake"]
          ])
    func updateValidatesPatchBeforeHostHandoff(arguments: [String]) async throws {
        #expect(throws: (any Error).self) {
            _ = try Cobble.parseAsRoot(arguments)
        }
        let run = try await PhotosCLITestHelper.run(arguments)
        #expect(run.exitCode == SmithExitCode.usageError.rawValue, "\(run.stdout)\(run.stderr)")
    }
}

extension PhotosWave1SlimmingTests {
    private static let stillID = "11111111-1111-4111-8111-111111111111"
    private static let videoID = "22222222-2222-4222-8222-222222222222"

    private static func seedTrimFixture(in root: URL) throws -> URL {
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, band: .band270)
        let database = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(database) }
        try PhotosSQLiteTestBuilder.insertAsset(database, band: .band270, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: stillID, filename: "11111111.HEIC", originalFilename: "IMG_1001.HEIC",
            kind: 0, width: 1206, height: 2622, orientation: 1, duration: 2.75,
            dateCreated: 786_240_100, rating: 0, originalFileSize: 3_456_789
        ))
        try PhotosSQLiteTestBuilder.insertAsset(database, band: .band270, seed: SyntheticAssetSeed(
            primaryKey: 2, uuid: videoID, filename: "22222222.MOV", originalFilename: "22222222.MOV",
            kind: 1, width: 1920, height: 1080, orientation: 6, duration: 12.36,
            dateCreated: 786_240_200, rating: 5, originalFileSize: 9_876_543
        ))
        try PhotosSQLiteTestBuilder.exec(database, """
            ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZORIENTATION INTEGER;
            ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZDATECREATED REAL;
            ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZTIMEZONEOFFSET INTEGER;
            ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZTIMEZONENAME VARCHAR;
            UPDATE ZADDITIONALASSETATTRIBUTES SET ZTIMEZONENAME = 'America/New_York', ZTIMEZONEOFFSET = -18000;
            INSERT INTO ZEXTENDEDATTRIBUTES (ZASSET, ZORIENTATION, ZDATECREATED, ZTIMEZONEOFFSET,
              ZTIMEZONENAME, ZDURATION, ZFLASHFIRED, ZFPS) VALUES
              (1, 1, 786240100, -18000, 'America/New_York', 2.75, 0, 0),
              (2, 6, 786240200, -18000, 'America/New_York', 12.36, 1, 29.97);
            INSERT INTO ZINTERNALRESOURCE (
                ZASSET, ZDATASTORESUBTYPE, ZLOCALAVAILABILITY, ZREMOTEAVAILABILITY
            ) VALUES
                (1, 1, 1, 1), (1, 28, 1, 0),
                (2, 1, 0, 1), (2, 2, 1, 1), (2, 18, 0, 1);
            """)
        return library
    }

    private static func assertTrimmedListPayload(service: PhotosService) throws {
        let listOut = try service.list().renderOutcomePage()
        let listJSON = try #require(JSONSerialization.jsonObject(with: listOut.stdout) as? [String: Any])
        let items = try #require(listJSON["results"] as? [[String: Any]])
        let stillList = try #require(items.first { $0["id"] as? String == stillID })
        let videoList = try #require(items.first { $0["id"] as? String == videoID })

        #expect(stillList["filename"] == nil && stillList["originalFilename"] as? String == "IMG_1001.HEIC")
        #expect(stillList["duration"] == nil && stillList["durationSeconds"] == nil)
        #expect(stillList["width"] == nil && stillList["height"] == nil && stillList["dimensions"] == nil)
        #expect((stillList["sizeBytes"] as? NSNumber)?.int64Value == 3_456_789)
        #expect(stillList["originalFileSize"] == nil)

        #expect(videoList["filename"] == nil && videoList["originalFilename"] as? String == "22222222.MOV")
        #expect(videoList["duration"] == nil && videoList["durationSeconds"] as? Double == 12.4)
        #expect((videoList["sizeBytes"] as? NSNumber)?.int64Value == 9_876_543)
    }

    private static func assertTrimmedGetPayloads(service: PhotosService) throws {
        let stillGetOut = try service.get(id: stillID).renderOutcomePage()
        let stillGetRoot = try #require(JSONSerialization.jsonObject(with: stillGetOut.stdout) as? [String: Any])
        #expect(stillGetRoot["total"] == nil)
        let stillDetail = try #require((stillGetRoot["results"] as? [[String: Any]])?.first)
        #expect(stillDetail["dimensions"] as? String == "1206x2622")
        #expect(stillDetail["width"] == nil && stillDetail["height"] == nil)
        #expect(stillDetail["rating"] == nil && stillDetail["orientation"] == nil)
        #expect(stillDetail["timezoneName"] as? String == "America/New_York")
        #expect(stillDetail["timezoneOffsetSeconds"] == nil)
        #expect(stillDetail["durationSeconds"] == nil && stillDetail["duration"] == nil)
        #expect(stillDetail["exif"] == nil && stillDetail["resources"] == nil)
        #expect(stillDetail["originalAvailability"] as? String == "local")
        #expect(stillDetail["editedAvailability"] == nil && stillDetail["pairedVideoAvailability"] == nil)

        let videoGetOut = try service.get(id: videoID).renderOutcomePage()
        let videoGetRoot = try #require(JSONSerialization.jsonObject(with: videoGetOut.stdout) as? [String: Any])
        let videoDetail = try #require((videoGetRoot["results"] as? [[String: Any]])?.first)
        #expect(videoDetail["dimensions"] as? String == "1920x1080")
        #expect(videoDetail["orientation"] as? Int == 6 && videoDetail["rating"] as? Int == 5)
        #expect(videoDetail["durationSeconds"] as? Double == 12.4)
        #expect((videoDetail["sizeBytes"] as? NSNumber)?.int64Value == 9_876_543)
        #expect(videoDetail["originalAvailability"] as? String == "remote")
        #expect(videoDetail["editedAvailability"] as? String == "local")
        #expect(videoDetail["pairedVideoAvailability"] as? String == "remote")
        let exif = try #require(videoDetail["exif"] as? [String: Any])
        #expect(exif["flashFired"] as? Bool == true && exif["fps"] as? Double == 30.0)
        for dropped in ["creationDate", "duration", "durationSeconds", "orientation",
                        "timezoneName", "timezoneOffsetSeconds", "location"] {
            #expect(exif[dropped] == nil)
        }
    }

    private static func extractCobbleCommands(from markdown: String) -> [String] {
        var commands: [String] = []
        var inFence = false
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                if line.hasPrefix("cobble ") { commands.append(line) }
                continue
            }
            for snippet in Self.inlineBacktickSpans(in: line) where snippet.hasPrefix("cobble ") {
                if snippet.contains("--help") || (snippet.contains("<") && snippet.contains(">")) {
                    continue
                }
                commands.append(snippet)
            }
        }
        return commands
    }

    private static func inlineBacktickSpans(in line: String) -> [String] {
        var spans: [String] = []
        var remainder = line[...]
        while let open = remainder.firstIndex(of: "`") {
            let afterOpen = remainder.index(after: open)
            guard let close = remainder[afterOpen...].firstIndex(of: "`") else { break }
            spans.append(String(remainder[afterOpen..<close]))
            remainder = remainder[remainder.index(after: close)...]
        }
        return spans
    }

    private static func shellTokens(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let active = quote {
                if char == active { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#", current.isEmpty {
                break
            } else if char.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
