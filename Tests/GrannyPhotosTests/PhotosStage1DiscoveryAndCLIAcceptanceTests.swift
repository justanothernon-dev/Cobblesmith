import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing

@Suite("Photos Stage 1 Discovery, Visibility, Albums, Pagination, and CLI Acceptance")
struct PhotosStage1CatalogAcceptanceTests {
    @Test("Library discovery merges preference plists, bookmarks, Pictures, and search roots and stamps meta")
    func libraryDiscoveryAndMetaStamping() throws {
        let home = try Stage1CatalogSupport.makeTempDir(prefix: "granny-photos-home")
        defer { try? FileManager.default.removeItem(at: home) }

        let fixture = try Stage1CatalogSupport.makeDiscoveryFixture(home: home)
        let service = PhotosService(
            discoveryConfig: fixture.config,
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)
        )

        let discovered = try service.libraries(searchRoots: [fixture.externalRoot.path])
        #expect(discovered.results.count == 4)
        let sysCanonical = fixture.systemLib.resolvingSymlinksInPath().path
        let extCanonical = fixture.externalLib.resolvingSymlinksInPath().path
        #expect(discovered.results.filter(\.isSystemLibrary).map(\.path) == [sysCanonical])
        #expect(discovered.results.first(where: { $0.path == extCanonical })?.isSystemLibrary == false)

        let externalQuery = try service.query(PhotosQueryRequest(libraryPath: fixture.externalLib.path))
        #expect(externalQuery.meta.libraryPath == extCanonical)
        #expect(externalQuery.meta.isSystemLibrary == false)

        let systemAlbums = try service.albums()
        #expect(systemAlbums.meta.libraryPath == sysCanonical)
        #expect(systemAlbums.meta.isSystemLibrary == true)
    }

    @Test("Query, get, and albums enforce trashed/hidden/burst rules, nested/cyclic folders, and 25-item pagination")
    func queryGetAlbumsVisibilityBurstsCyclesAndPagination() throws {
        let root = try Stage1CatalogSupport.makeTempDir(prefix: "granny-photos-core")
        defer { try? FileManager.default.removeItem(at: root) }

        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Catalog.photoslibrary")
        try Stage1CatalogSupport.seedCatalogAssets(in: bundle)
        try Stage1CatalogSupport.seedCatalogAlbums(in: bundle)

        let service = PhotosService(
            discoveryConfig: PhotosDiscoveryConfig(homeDirectory: root, spotlightLibraryPaths: []),
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0)
        )

        let defaultPage = try service.query(PhotosQueryRequest(libraryPath: bundle.path))
        #expect(defaultPage.results.count == 25)
        #expect(defaultPage.meta.total == 28)
        let cursor = try #require(defaultPage.meta.nextCursor)
        let secondPage = try service.query(PhotosQueryRequest(libraryPath: bundle.path, cursor: cursor))
        #expect(secondPage.results.count == 3)
        #expect(secondPage.meta.nextCursor == nil)

        try Stage1CatalogSupport.assertVisibilityAndBurstQueries(service: service, bundlePath: bundle.path)
        try Stage1CatalogSupport.assertGetDetailsAndAlbumHierarchy(service: service, bundle: bundle)
    }
}

private enum Stage1CatalogSupport {
    static let heroUUID = "40000000-0000-0000-0000-000000000001"
    static let equatorUUID = "40000000-0000-0000-0000-000000000002"
    static let hiddenUUID = "40000000-0000-0000-0000-000000000003"
    static let trashedUUID = "40000000-0000-0000-0000-000000000004"
    static let burstPickUUID = "40000000-0000-0000-0000-000000000005"
    static let burstFrame2UUID = "40000000-0000-0000-0000-000000000006"
    static let burstFrame3UUID = "40000000-0000-0000-0000-000000000007"

    struct DiscoveryFixture {
        let systemLib: URL
        let externalLib: URL
        let externalRoot: URL
        let config: PhotosDiscoveryConfig
    }

    static func assertVisibilityAndBurstQueries(service: PhotosService, bundlePath: String) throws {
        let allVisible = try service.query(PhotosQueryRequest(libraryPath: bundlePath, all: true))
        #expect(allVisible.results.count == 28)
        #expect(!allVisible.results.contains { $0.id == hiddenUUID || $0.id == trashedUUID })
        let burstItem = try #require(allVisible.results.first { $0.id == burstPickUUID })
        #expect(burstItem.isBurst == true && burstItem.burstCount == 3)
        #expect(!allVisible.results.contains { $0.id == burstFrame2UUID })

        let withHiddenAndBursts = try service.query(PhotosQueryRequest(
            libraryPath: bundlePath, includeHidden: true, includeBurstMembers: true, all: true
        ))
        #expect(withHiddenAndBursts.results.count == 31)
        #expect(withHiddenAndBursts.results.contains { $0.id == hiddenUUID })
        #expect(!withHiddenAndBursts.results.contains { $0.id == trashedUUID })

        let favSearch = try service.query(PhotosQueryRequest(
            libraryPath: bundlePath, text: "Harbor", favorite: true
        ))
        #expect(favSearch.results.map(\.id) == [heroUUID])
        #expect(favSearch.results.first?.location == PhotoCoordinate(latitude: 40.7128, longitude: -74.0060))
    }

    static func assertGetDetailsAndAlbumHierarchy(service: PhotosService, bundle: URL) throws {
        let zeroLoc = try service.get(id: equatorUUID, libraryPath: bundle.path).results.first
        #expect(zeroLoc?.location == PhotoCoordinate(latitude: 0.0, longitude: 0.0))
        #expect(try service.get(id: hiddenUUID, libraryPath: bundle.path).results.first?.isHidden == true)

        let burstMemberDetail = try service.get(
            id: "\(burstFrame2UUID)/L0/001", libraryPath: bundle.path
        ).results.first
        #expect(burstMemberDetail?.id == burstFrame2UUID)
        #expect(burstMemberDetail?.burstId == "BURST-GROUP-01")
        #expect(burstMemberDetail?.isBurstPick == false)
        #expect(burstMemberDetail?.burstMemberIds.count == 3)

        #expect(throws: GrannyError.self) { _ = try service.get(id: trashedUUID, libraryPath: bundle.path) }

        let albums = try service.albums(libraryPath: bundle.path)
        let paths = albums.results.map(\.path)
        #expect(paths.contains("Trips/Japan") && paths.contains("2025/Highlights") && paths.contains("2026/Highlights"))
        #expect(!paths.contains { $0.contains("Root") || $0.contains("Import Session") })
        #expect(try #require(albums.results.first { $0.path == "Trips/Japan" }).assetCount == 1)

        let albumsWithHidden = try service.albums(libraryPath: bundle.path, includeHidden: true)
        #expect(try #require(albumsWithHidden.results.first { $0.path == "Trips/Japan" }).assetCount == 2)

        let cliOut = try runCLI(arguments: ["photos", "query", "--library", bundle.path, "--limit", "2", "--direct"])
        #expect(cliOut.exitCode == 0)
        let parsed = try JSONSerialization.jsonObject(with: Data(cliOut.stdout.utf8)) as? [String: Any]
        #expect((parsed?["meta"] as? [String: Any])?["isSystemLibrary"] as? Bool == false)
        #expect((parsed?["results"] as? [[String: Any]])?.count == 2)
    }

    static func makeDiscoveryFixture(home: URL) throws -> DiscoveryFixture {
        let pictures = home.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let systemLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "SystemMain.photoslibrary")
        _ = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Archive2024.photoslibrary")

        let externalRoot = home.appendingPathComponent("ExternalVolume", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        let externalLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: externalRoot, name: "FieldBackup.photoslibrary", band: .band270
        )
        let symlinkAlias = externalRoot.appendingPathComponent("AliasBackup.photoslibrary")
        try FileManager.default.createSymbolicLink(at: symlinkAlias, withDestinationURL: externalLib)

        let bookmarkDir = home.appendingPathComponent("Bookmarks", isDirectory: true)
        try FileManager.default.createDirectory(at: bookmarkDir, withIntermediateDirectories: true)
        let bookmarkedLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: bookmarkDir, name: "Bookmarked.photoslibrary"
        )
        let bookmarkData = try bookmarkedLib.bookmarkData(options: [.minimalBookmark])

        let prefsDir = home.appendingPathComponent("prefs", isDirectory: true)
        try FileManager.default.createDirectory(at: prefsDir, withIntermediateDirectories: true)
        let groupPlist = prefsDir.appendingPathComponent("group.photolibraryd.plist")
        let photosPlist = prefsDir.appendingPathComponent("com.apple.Photos.plist")
        try PropertyListSerialization.data(
            fromPropertyList: ["SystemLibraryPath": systemLib.path], format: .binary, options: 0
        ).write(to: groupPlist)
        try PropertyListSerialization.data(
            fromPropertyList: ["IPXDefaultLibraryURLBookmark": bookmarkData], format: .binary, options: 0
        ).write(to: photosPlist)

        let config = PhotosDiscoveryConfig(
            homeDirectory: home, photolibrarydGroupPlistURL: groupPlist,
            photosAppPlistURL: photosPlist, spotlightLibraryPaths: []
        )
        return DiscoveryFixture(
            systemLib: systemLib, externalLib: externalLib, externalRoot: externalRoot, config: config
        )
    }

    static func seedCatalogAssets(in bundle: URL) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        let band = SyntheticPhotosSchemaBand.band261
        let seeds: [SyntheticAssetSeed] = [
            SyntheticAssetSeed(
                primaryKey: 1, uuid: heroUUID, filename: "HERO.HEIC", originalFilename: "HarborView.HEIC",
                kindSubtype: 2, dateCreated: 786_250_000, favorite: 1, adjustmentsState: 1,
                latitude: 40.7128, longitude: -74.0060, title: "Harbor Dawn", caption: "Golden tide",
                keywords: ["harbor", "dawn"]
            ),
            SyntheticAssetSeed(
                primaryKey: 2, uuid: equatorUUID, filename: "EQUATOR.JPG", originalFilename: "Equator.JPG",
                dateCreated: 786_249_000, latitude: 0.0, longitude: 0.0
            ),
            SyntheticAssetSeed(
                primaryKey: 3, uuid: hiddenUUID, filename: "HIDDEN.JPG", originalFilename: "Hidden.JPG",
                dateCreated: 786_248_000, hidden: 1
            ),
            SyntheticAssetSeed(
                primaryKey: 4, uuid: trashedUUID, filename: "TRASHED.JPG", originalFilename: "Trashed.JPG",
                dateCreated: 786_247_000, trashedState: 1
            ),
            SyntheticAssetSeed(
                primaryKey: 5, uuid: burstPickUUID, filename: "BURST_1.JPG", originalFilename: "Burst1.JPG",
                dateCreated: 786_246_000, avalancheUUID: "BURST-GROUP-01", avalanchePickType: 52
            ),
            SyntheticAssetSeed(
                primaryKey: 6, uuid: burstFrame2UUID, filename: "BURST_2.JPG", originalFilename: "Burst2.JPG",
                dateCreated: 786_245_900, avalancheUUID: "BURST-GROUP-01", avalanchePickType: 2
            ),
            SyntheticAssetSeed(
                primaryKey: 7, uuid: burstFrame3UUID, filename: "BURST_3.JPG", originalFilename: "Burst3.JPG",
                dateCreated: 786_245_800, avalancheUUID: "BURST-GROUP-01", avalanchePickType: 2
            )
        ]
        for seed in seeds { try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: seed) }
        for idx in 0..<25 {
            let rowKey = 100 + idx
            let suffix = String(format: "%012d", rowKey)
            try PhotosSQLiteTestBuilder.insertAsset(handle, band: band, seed: SyntheticAssetSeed(
                primaryKey: rowKey, uuid: "50000000-0000-0000-0000-\(suffix)",
                filename: "FILL_\(idx).JPG", originalFilename: "Fill_\(idx).JPG",
                dateCreated: Double(786_200_000 - idx * 60)
            ))
        }
    }

    static func seedCatalogAlbums(in bundle: URL) throws {
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        let band = SyntheticPhotosSchemaBand.band261
        let folders: [SyntheticFolderSeed] = [
            SyntheticFolderSeed(primaryKey: 1, uuid: "F0000000-0000-0000-0000-000000000001", title: "Root", kind: 3999),
            SyntheticFolderSeed(
                primaryKey: 2, uuid: "F0000000-0000-0000-0000-000000000002", title: "Trips", parentPrimaryKey: 1
            ),
            SyntheticFolderSeed(
                primaryKey: 3, uuid: "F0000000-0000-0000-0000-000000000003", title: "2025", parentPrimaryKey: 1
            ),
            SyntheticFolderSeed(
                primaryKey: 4, uuid: "F0000000-0000-0000-0000-000000000004", title: "2026", parentPrimaryKey: 1
            ),
            SyntheticFolderSeed(
                primaryKey: 5, uuid: "F0000000-0000-0000-0000-000000000005", title: "CycleA", parentPrimaryKey: 6
            ),
            SyntheticFolderSeed(
                primaryKey: 6, uuid: "F0000000-0000-0000-0000-000000000006", title: "CycleB", parentPrimaryKey: 5
            )
        ]
        for folder in folders { try PhotosSQLiteTestBuilder.insertFolder(handle, band: band, seed: folder) }

        let albums: [SyntheticUserAlbumSeed] = [
            SyntheticUserAlbumSeed(
                primaryKey: 20, uuid: "A0000000-0000-0000-0000-000000000020",
                title: "Japan", parentPrimaryKey: 2, assetPrimaryKeys: [1, 3, 4]
            ),
            SyntheticUserAlbumSeed(
                primaryKey: 21, uuid: "A0000000-0000-0000-0000-000000000021",
                title: "Highlights", parentPrimaryKey: 3, assetPrimaryKeys: [1]
            ),
            SyntheticUserAlbumSeed(
                primaryKey: 22, uuid: "A0000000-0000-0000-0000-000000000022",
                title: "Highlights", parentPrimaryKey: 4, assetPrimaryKeys: [2]
            ),
            SyntheticUserAlbumSeed(
                primaryKey: 23, uuid: "A0000000-0000-0000-0000-000000000023",
                title: "Import Session", kind: 1506, parentPrimaryKey: 1, assetPrimaryKeys: [1]
            ),
            SyntheticUserAlbumSeed(
                primaryKey: 24, uuid: "A0000000-0000-0000-0000-000000000024",
                title: "Cyclic Set", parentPrimaryKey: 5, assetPrimaryKeys: [1]
            )
        ]
        for album in albums { try PhotosSQLiteTestBuilder.insertUserAlbum(handle, band: band, seed: album) }
    }

    static func runCLI(arguments: [String]) throws -> (exitCode: Int32, stdout: String) {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw GrannyError(code: "missing_binary", message: "granny debug binary not found")
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: outData, encoding: .utf8) ?? ""
        return (process.terminationStatus, text)
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
