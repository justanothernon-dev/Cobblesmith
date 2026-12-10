import SmithTestSupport
import Darwin
import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosStage1AcceptanceTests {
    @Test("Package.swift sets macOS 27 floor and zero new external packages; Info.plist and entitlements hold")
    func packagingManifestAndOSFloorGuard() throws {
        let packageText = try String(
            contentsOf: Stage1Support.repoRoot.appendingPathComponent("Package.swift"),
            encoding: .utf8
        )
        #expect(packageText.contains(#".macOS("27.0")"#))
        let externalPackages = packageText.components(separatedBy: ".package(url:").count - 1
        #expect(externalPackages == 8)

        let infoData = try Data(contentsOf: Stage1Support.repoRoot.appendingPathComponent("Packaging/Info.plist"))
        let infoPlist = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        #expect(infoPlist?["LSMinimumSystemVersion"] as? String == "27.0")
        #expect((infoPlist?["NSPhotoLibraryUsageDescription"] as? String)?.isEmpty == false)
        #expect((infoPlist?["NSPhotoLibraryAddUsageDescription"] as? String)?.isEmpty == false)
        #expect(infoPlist?["PHPhotoLibraryPreventAutomaticLimitedAccessAlert"] as? Bool == true)

        let entData = try Data(
            contentsOf: Stage1Support.repoRoot.appendingPathComponent("Packaging/Cobblesmith.entitlements")
        )
        let entPlist = try PropertyListSerialization.propertyList(from: entData, format: nil) as? [String: Any]
        #expect(entPlist?["com.apple.security.personal-information.photos-library"] as? Bool == true)
    }

    @Test("Doctor passively checks Photos Read/Write status and authorize prompts only when not_determined")
    func doctorAndAuthorizePhotosPermissions() async throws {
        let registry = DomainRegistry(descriptors: [CobblePhotosDomain.descriptor])
        let grantedEnv = FixtureSystemEnvironment(snapshot: Stage1Support.makeSnapshot(photos: .granted),
                                                  isInteractiveTTY: true)
        let healthy = try DoctorService(environment: grantedEnv, registry: registry)
            .evaluate(executionMode: .permissionHost)
        #expect(grantedEnv.requestPhotosCallCount == 0)
        #expect(healthy.healthy == true)
        #expect(healthy.permissions.photos == .granted)

        let nonGranted: [PhotosAccessStatus] = [.notDetermined, .limited, .addOnly, .denied, .restricted]
        for status in nonGranted {
            let env = FixtureSystemEnvironment(
                snapshot: Stage1Support.makeSnapshot(photos: status),
                isInteractiveTTY: true,
                photosAfterPrompt: status == .notDetermined ? .granted : status
            )
            let doctor = try DoctorService(environment: env, registry: registry)
                .evaluate(executionMode: .permissionHost)
            #expect(env.requestPhotosCallCount == 0)
            #expect(doctor.healthy == false)
            #expect(doctor.permissions.photos == status)
            #expect(doctor.remediations.contains { $0.localizedCaseInsensitiveContains("photos") })
            if status == .notDetermined {
                #expect(doctor.remediations.contains { $0.contains("cobble authorize") })
            }

            let auth = try await AuthorizeService(environment: env, registry: registry)
                .authorize(executionMode: .permissionHost)
            if status == .notDetermined {
                #expect(
                    env.requestPhotosCallCount == 1
                        && auth.prompted.contains("photos")
                        && auth.newlyGranted.contains("photos")
                        && auth.permissions.photos == .granted
                )
                #expect(!auth.manualSteps.contains { $0.localizedCaseInsensitiveContains("photos") })
            } else {
                #expect(env.requestPhotosCallCount == 0 && !auth.prompted.contains("photos"))
                #expect(auth.manualSteps.contains { $0.localizedCaseInsensitiveContains("photos") })
            }
        }
    }

    @Test("Schema resolver dynamically maps all 4 macOS 26.0-27.3 bands and fails closed on legacy or broken DDL")
    func schemaBandsAndFailClosedValidation() throws {
        let root = try Stage1Support.makeTempDir(prefix: "cobble-photos-bands")
        defer { try? FileManager.default.removeItem(at: root) }

        for band in SyntheticPhotosSchemaBand.allCases {
            try Stage1Support.verifySchemaBand(band, in: root)
        }
        try Stage1Support.assertUnsupportedSchemaFailsClosed(in: root)
    }

    @Test("Read-only WAL store sees uncheckpointed WAL commits, handles SQLITE_BUSY retry, and maps FDA denial")
    func walVisibilityBusyRetryAndPermissionMapping() throws {
        let root = try Stage1Support.makeTempDir(prefix: "cobble-photos-wal")
        defer { try? FileManager.default.removeItem(at: root) }

        let walBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "LiveWAL.photoslibrary")
        let walDBPath = walBundle.appendingPathComponent("database/Photos.sqlite").path
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(path: walDBPath)
        defer { sqlite3_close(writer) }
        try PhotosSQLiteTestBuilder.exec(writer, "PRAGMA wal_autocheckpoint = 0;")
        try PhotosSQLiteTestBuilder.insertAsset(
            writer, band: .band261,
            seed: SyntheticAssetSeed(
                primaryKey: 1, uuid: "20000000-0000-0000-0000-000000000001",
                filename: "CHECKPOINTED.JPG", originalFilename: "CHECKPOINTED.JPG", dateCreated: 786_240_100
            )
        )
        try PhotosSQLiteTestBuilder.exec(writer, "PRAGMA wal_checkpoint(TRUNCATE);")
        try PhotosSQLiteTestBuilder.exec(writer, "BEGIN IMMEDIATE;")
        try PhotosSQLiteTestBuilder.insertAsset(
            writer, band: .band261,
            seed: SyntheticAssetSeed(
                primaryKey: 2, uuid: "20000000-0000-0000-0000-000000000002",
                filename: "UNCHECKPOINTED_WAL.JPG", originalFilename: "UNCHECKPOINTED_WAL.JPG", dateCreated: 786_240_200
            )
        )
        try PhotosSQLiteTestBuilder.exec(writer, "COMMIT;")

        let service = Stage1Support.makeService(home: root)
        let walQuery = try service.query(PhotosQueryRequest(libraryPath: walBundle.path))
        #expect(walQuery.results.map(\.id) == [
            "20000000-0000-0000-0000-000000000002",
            "20000000-0000-0000-0000-000000000001"
        ])

        try Stage1Support.assertBusyRetryAndExhaustion(in: root, service: service)
        try Stage1Support.assertPermissionDeniedMapsToFDA(in: root, service: service)
    }
}

private enum Stage1Support {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func verifySchemaBand(_ band: SyntheticPhotosSchemaBand, in root: URL) throws {
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: root, name: "Band-\(band.modelVersion).photoslibrary", band: band
        )
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        let uuid = "11111111-2222-3333-4444-555555555555"
        try PhotosSQLiteTestBuilder.insertAsset(
            handle, band: band,
            seed: SyntheticAssetSeed(
                primaryKey: 1, uuid: uuid.lowercased(), filename: "IMG_0001.HEIC",
                originalFilename: "Coastline.HEIC", favorite: 1, title: "Coastal Cliff",
                caption: "Morning mist", keywords: ["coast", "mist"],
                rating: band.isMacOS27OrNewer ? 4 : nil
            )
        )
        try PhotosSQLiteTestBuilder.insertUserAlbum(
            handle, band: band,
            seed: SyntheticUserAlbumSeed(
                primaryKey: 10, uuid: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                title: "Portfolio", assetPrimaryKeys: [1]
            )
        )
        sqlite3_close(handle)

        let service = makeService(home: root)
        let queried = try service.query(PhotosQueryRequest(libraryPath: bundle.path, keyword: "coast"))
        #expect(queried.results.map(\.id) == [uuid])
        if band.isMacOS27OrNewer { #expect(queried.results.first?.rating == 4) }

        let detail = try service.get(id: uuid, libraryPath: bundle.path)
        #expect(detail.results.first?.keywords.sorted() == ["coast", "mist"])
        #expect(detail.results.first?.albums.count == 1)
        #expect(try service.albums(libraryPath: bundle.path).results.first?.assetCount == 1)
    }

    static func assertUnsupportedSchemaFailsClosed(in root: URL) throws {
        let legacyBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Legacy15.photoslibrary")
        let legacyHandle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: legacyBundle.appendingPathComponent("database/Photos.sqlite").path
        )
        try PhotosSQLiteTestBuilder.exec(legacyHandle, "DELETE FROM Z_METADATA;")
        try PhotosSQLiteTestBuilder.insertMetadata(legacyHandle, modelVersion: 18_508)
        sqlite3_close(legacyHandle)

        let brokenBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "BrokenJoin.photoslibrary")
        let brokenHandle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: brokenBundle.appendingPathComponent("database/Photos.sqlite").path
        )
        try PhotosSQLiteTestBuilder.exec(brokenHandle, "DROP TABLE Z_33ASSETS;")
        sqlite3_close(brokenHandle)

        let service = makeService(home: root)
        for badPath in [legacyBundle.path, brokenBundle.path] {
            do {
                _ = try service.query(PhotosQueryRequest(libraryPath: badPath))
                Issue.record("Expected unsupported_photos_schema for \(badPath)")
            } catch let error as SmithError {
                #expect(error.code == "unsupported_photos_schema")
            }
        }
    }

    static func assertBusyRetryAndExhaustion(in root: URL, service: PhotosService) throws {
        let busyBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: root, name: "BusyLock.photoslibrary", journalMode: "DELETE"
        )
        let busyDB = busyBundle.appendingPathComponent("database/Photos.sqlite").path
        let seeder = try PhotosSQLiteTestBuilder.openReadWrite(path: busyDB)
        try PhotosSQLiteTestBuilder.insertAsset(
            seeder, band: .band261,
            seed: SyntheticAssetSeed(
                primaryKey: 1, uuid: "30000000-0000-0000-0000-000000000001",
                filename: "LOCKED.JPG", originalFilename: "LOCKED.JPG"
            )
        )
        sqlite3_close(seeder)

        let lockReady = DispatchSemaphore(value: 0)
        let lockFinished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            if let transient = try? PhotosSQLiteTestBuilder.openReadWrite(path: busyDB) {
                try? PhotosSQLiteTestBuilder.exec(transient, "BEGIN EXCLUSIVE;")
                try? PhotosSQLiteTestBuilder.exec(
                    transient, "INSERT INTO ZKEYWORD (Z_ENT, ZTITLE) VALUES (52, 'transient-lock');"
                )
                lockReady.signal()
                Thread.sleep(forTimeInterval: 0.12)
                try? PhotosSQLiteTestBuilder.exec(transient, "ROLLBACK;")
                sqlite3_close(transient)
            } else {
                lockReady.signal()
            }
            lockFinished.signal()
        }
        lockReady.wait()
        #expect(try service.query(PhotosQueryRequest(libraryPath: busyBundle.path)).results.count == 1)
        lockFinished.wait()

        let lockerTwo = try PhotosSQLiteTestBuilder.openReadWrite(path: busyDB)
        defer {
            try? PhotosSQLiteTestBuilder.exec(lockerTwo, "ROLLBACK;")
            sqlite3_close(lockerTwo)
        }
        try PhotosSQLiteTestBuilder.exec(lockerTwo, "BEGIN EXCLUSIVE;")
        try PhotosSQLiteTestBuilder.exec(lockerTwo, "INSERT INTO ZKEYWORD (Z_ENT, ZTITLE) VALUES (52, 'held-lock');")
        do {
            _ = try service.query(PhotosQueryRequest(libraryPath: busyBundle.path))
            Issue.record("Expected busy failure when exclusive lock stays held")
        } catch let error as SmithError {
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
    }

    static func assertPermissionDeniedMapsToFDA(in root: URL, service: PhotosService) throws {
        guard geteuid() != 0 else { return }
        let lockedBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Denied.photoslibrary")
        let dbFile = lockedBundle.appendingPathComponent("database/Photos.sqlite")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dbFile.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dbFile.path) }

        do {
            _ = try service.query(PhotosQueryRequest(libraryPath: lockedBundle.path))
            Issue.record("Expected full_disk_access error on unreadable Photos.sqlite")
        } catch let error as SmithError {
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.missingPermission == "full_disk_access")
        }
    }

    static func makeSnapshot(photos: PhotosAccessStatus) -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: ["com.apple.security.personal-information.photos-library"],
            permissions: PermissionSummary(
                contacts: .granted, calendars: .granted, photos: photos,
                fullDiskAccess: .granted, accessibility: .granted, automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: ["photos"]
        )
    }

    static func makeService(home: URL) -> PhotosService {
        PhotosService(
            discoveryConfig: PhotosDiscoveryConfig(homeDirectory: home)
        )
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

extension CobblePhotosSuite.PhotosStage1AcceptanceTests {
    @Test("albums keeps the Shared Album owner in summary view and participant contacts in full view")
    func sharedAlbumOwnerAndParticipantsByView() async throws {
        let root = try Stage1Support.makeTempDir(prefix: "cobble-photos-shared-view")
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Shared.photoslibrary")
        try Stage2DecoderSupport.seedPlacesAndSharedAlbums(in: bundle, band: .band261)
        var name = PersonNameComponents()
        name.givenName = "Fixture"
        name.familyName = "Owner"
        let archive = try NSKeyedArchiver.archivedData(
            withRootObject: name as NSPersonNameComponents, requiringSecureCoding: true
        )
        let hex = archive.map { String(format: "%02x", $0) }.joined()
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: bundle.appendingPathComponent("database/Photos.sqlite").path
        )
        try PhotosSQLiteTestBuilder.exec(handle, """
            UPDATE ZSHAREPARTICIPANT SET ZNAMECOMPONENTS = X'\(hex)', ZPHONENUMBER = '+15550100';
            """)
        sqlite3_close(handle)

        func sharedAlbum(_ view: String) async throws -> [String: Any] {
            let run = try await PhotosCLITestHelper.run(
                ["photos", "albums", "--library", bundle.path, "--view", view, "--direct"]
            )
            #expect(run.exitCode == 0, "\(run.stdout) \(run.stderr)")
            let albums = try #require(PhotosCLITestHelper.parseJSON(run.stdout)["results"] as? [[String: Any]])
            return try #require(albums.first { $0["kind"] as? String == "shared" })
        }

        let summary = try await sharedAlbum("summary")
        #expect(summary["owner"] as? String == "Fixture Owner")
        #expect(summary["participants"] == nil)
        #expect(summary["commentCount"] == nil && summary["likeCount"] == nil)

        let full = try await sharedAlbum("full")
        #expect(full["owner"] as? String == "Fixture Owner")
        #expect(full["commentCount"] == nil && full["likeCount"] == nil)
        let participant = try #require((full["participants"] as? [[String: Any]])?.first)
        #expect(participant["name"] as? String == "Fixture Owner")
        #expect(participant["email"] as? String == "owner@example.test")
        #expect(participant["phone"] as? String == "+15550100")
        #expect(participant["role"] as? String == "owner")
        #expect(participant["isCurrentUser"] as? Bool == true)
    }
}
