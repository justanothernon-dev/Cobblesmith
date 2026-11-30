import CryptoKit
import Foundation
import GrannyCore
import GrannyPhotos
import Testing

@Suite("Photos Stage 2 Export Variants, iCloud Downloads, and Path Safety Acceptance")
struct PhotosStage2ExportAcceptanceTests {
    private static let editedLiveUUID = "71000000-0000-0000-0000-000000000001"
    private static let rawPairUUID = "71000000-0000-0000-0000-000000000002"
    private static let cloudUUID = "71000000-0000-0000-0000-000000000003"

    @Test("Export requires Photos Read/Write consent and fails closed on non-system or unverified libraries")
    func permissionAndSystemLibraryBridgeGuards() async throws {
        let root = try Stage2ExportSupport.makeTempDir(prefix: "granny-s2-exp-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        let libs = try Stage2ExportSupport.makeSystemAndBackupLibraries(in: root)
        let outDir = root.appendingPathComponent("exports", isDirectory: true)

        let deniedService = Stage2ExportSupport.makeService(
            config: libs.config,
            engine: FixturePhotosLibraryEngine(authStatus: .denied)
        )
        do {
            _ = try await deniedService.export(PhotosExportRequest(ids: [Self.editedLiveUUID], outputPath: outDir.path))
            Issue.record("Expected photos_permission_required")
        } catch let error as GrannyError {
            #expect(error.code == "photos_permission_required")
            #expect(error.exitCode == .permissionOrGuardBlocked)
            #expect(error.remediation?.contains("granny authorize") == true)
        }

        let nonSysService = Stage2ExportSupport.makeService(config: libs.config, engine: FixturePhotosLibraryEngine())
        do {
            _ = try await nonSysService.export(PhotosExportRequest(
                ids: [Self.editedLiveUUID], outputPath: outDir.path, libraryPath: libs.backupLib.path
            ))
            Issue.record("Expected non_system_library_unsupported")
        } catch let error as GrannyError {
            #expect(error.code == "non_system_library_unsupported")
            #expect(error.exitCode == .permissionOrGuardBlocked)
        }

        let badBridgeService = Stage2ExportSupport.makeService(
            config: libs.config,
            engine: FixturePhotosLibraryEngine(failBridgeVerification: true)
        )
        do {
            _ = try await badBridgeService.export(PhotosExportRequest(
                ids: [Self.editedLiveUUID], outputPath: outDir.path, libraryPath: libs.systemLib.path
            ))
            Issue.record("Expected library_identity_unverified")
        } catch let error as GrannyError {
            #expect(error.code == "library_identity_unverified")
        }
    }

    @Test("Variants current, original (multi-file Live/RAW), and preview stage atomically with SHA-256 receipts")
    func exportVariantsMultiFileCompletenessAndOverwriteSafety() async throws {
        let root = try Stage2ExportSupport.makeTempDir(prefix: "granny-s2-exp-variants")
        defer { try? FileManager.default.removeItem(at: root) }
        let libs = try Stage2ExportSupport.makeSystemAndBackupLibraries(in: root)
        let engine = Stage2ExportSupport.makeRichFixtureEngine()
        let service = Stage2ExportSupport.makeService(config: libs.config, engine: engine)

        let currentDir = root.appendingPathComponent("out-current", isDirectory: true)
        let currentOut = try await service.export(PhotosExportRequest(
            ids: [Self.editedLiveUUID], outputPath: currentDir.path
        ))
        let currentReceipt = try #require(currentOut.results.first)
        #expect(currentReceipt.variant == .current)
        #expect(currentReceipt.files.map(\.role).sorted() == ["full_size_paired_video", "full_size_photo"])
        for file in currentReceipt.files {
            let diskData = try Data(contentsOf: URL(fileURLWithPath: file.path))
            let expectedHex = SHA256.hash(data: diskData).map { String(format: "%02x", $0) }.joined()
            #expect(Int64(diskData.count) == file.byteCount)
            #expect(file.sha256 == expectedHex)
        }

        let origDir = root.appendingPathComponent("out-orig", isDirectory: true)
        let origOut = try await service.export(PhotosExportRequest(
            ids: [Self.editedLiveUUID, Self.rawPairUUID], outputPath: origDir.path, variant: .original
        ))
        #expect(origOut.results.count == 2)
        #expect(origOut.results[0].files.map(\.role).sorted() == ["paired_video", "photo"])
        #expect(origOut.results[1].files.map(\.role).sorted() == ["photo", "raw_alternate"])

        await #expect(throws: GrannyError.self) {
            _ = try await service.export(PhotosExportRequest(
                ids: [Self.rawPairUUID], outputPath: origDir.path, variant: .original, overwrite: false
            ))
        }
        let overwritten = try await service.export(PhotosExportRequest(
            ids: [Self.rawPairUUID], outputPath: origDir.path, variant: .original, overwrite: true
        ))
        #expect(overwritten.results.first?.files.count == 2)

        let previewOut = try await service.export(PhotosExportRequest(
            ids: [Self.editedLiveUUID], outputPath: root.appendingPathComponent("out-prev").path, variant: .preview
        ))
        #expect(previewOut.results.first?.degraded == true)
        #expect(previewOut.results.first?.files.count == 1)
    }

    @Test("Export defaults to local-only icloud_download_required and cancels timed-out --download requests")
    func cloudPolicyTimeoutCancellationAndSymlinkRefusal() async throws {
        let root = try Stage2ExportSupport.makeTempDir(prefix: "granny-s2-exp-cloud")
        defer { try? FileManager.default.removeItem(at: root) }
        let libs = try Stage2ExportSupport.makeSystemAndBackupLibraries(in: root)
        let engine = Stage2ExportSupport.makeRichFixtureEngine()
        let service = Stage2ExportSupport.makeService(config: libs.config, engine: engine)
        let outDir = root.appendingPathComponent("cloud-out", isDirectory: true)

        do {
            _ = try await service.export(PhotosExportRequest(ids: [Self.cloudUUID], outputPath: outDir.path))
            Issue.record("Expected icloud_download_required when download is false")
        } catch let error as GrannyError {
            #expect(error.code == "icloud_download_required")
        }

        let downloaded = try await service.export(PhotosExportRequest(
            ids: [Self.cloudUUID], outputPath: outDir.path, download: true
        ))
        #expect(downloaded.results.first?.downloadedFromCloud == true)

        engine.simulatedStreamDelaySeconds = 2.0
        do {
            _ = try await service.export(PhotosExportRequest(
                ids: [Self.cloudUUID],
                outputPath: root.appendingPathComponent("timeout-out").path,
                download: true,
                timeoutSeconds: 0.05
            ))
            Issue.record("Expected icloud_download_timed_out")
        } catch let error as GrannyError {
            #expect(error.code == "icloud_download_timed_out")
            #expect(!engine.cancelledResourceRequests.isEmpty)
        }

        await #expect(throws: GrannyError.self) {
            _ = try await service.export(PhotosExportRequest(
                ids: [Self.editedLiveUUID],
                outputPath: libs.systemLib.appendingPathComponent("originals").path
            ))
        }
    }
}

private enum Stage2ExportSupport {
    struct ExportLibrariesFixture {
        let systemLib: URL
        let backupLib: URL
        let config: PhotosDiscoveryConfig
    }

    private static let editedLiveUUID = "71000000-0000-0000-0000-000000000001"
    private static let rawPairUUID = "71000000-0000-0000-0000-000000000002"
    private static let cloudUUID = "71000000-0000-0000-0000-000000000003"

    static func makeSystemAndBackupLibraries(in root: URL) throws -> ExportLibrariesFixture {
        let pictures = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let sysLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Photos Library.photoslibrary")
        let backupLib = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "BackupCopy.photoslibrary")
        let config = PhotosDiscoveryConfig(homeDirectory: root, spotlightLibraryPaths: [])
        return ExportLibrariesFixture(systemLib: sysLib, backupLib: backupLib, config: config)
    }

    static func makeRichFixtureEngine() -> FixturePhotosLibraryEngine {
        let liveAsset = PhotoEngineAssetRecord(
            id: editedLiveUUID,
            isEdited: true,
            isLivePhoto: true,
            resources: [
                PhotoEngineResourceDescriptor(
                    resourceId: "r-orig-img", role: "photo", filename: "IMG_1001.HEIC", uti: "public.heic"
                ),
                PhotoEngineResourceDescriptor(
                    resourceId: "r-orig-mov", role: "paired_video", filename: "IMG_1001.MOV",
                    uti: "com.apple.quicktime-movie"
                ),
                PhotoEngineResourceDescriptor(
                    resourceId: "r-edit-img", role: "full_size_photo", filename: "IMG_E1001.JPG", uti: "public.jpeg"
                ),
                PhotoEngineResourceDescriptor(
                    resourceId: "r-edit-mov", role: "full_size_paired_video", filename: "IMG_E1001.MOV",
                    uti: "com.apple.quicktime-movie"
                )
            ]
        )
        let rawAsset = PhotoEngineAssetRecord(
            id: rawPairUUID,
            isRawPair: true,
            resources: [
                PhotoEngineResourceDescriptor(
                    resourceId: "r-raw-jpg", role: "photo", filename: "DSC_2002.JPG", uti: "public.jpeg"
                ),
                PhotoEngineResourceDescriptor(
                    resourceId: "r-raw-dng", role: "raw_alternate", filename: "DSC_2002.DNG",
                    uti: "com.adobe.raw-image"
                )
            ]
        )
        let cloudAsset = PhotoEngineAssetRecord(
            id: cloudUUID,
            resources: [
                PhotoEngineResourceDescriptor(
                    resourceId: "r-cloud-img", role: "photo", filename: "CLOUD_3003.HEIC",
                    uti: "public.heic", isLocallyAvailable: false
                )
            ]
        )
        return FixturePhotosLibraryEngine(
            assets: [liveAsset, rawAsset, cloudAsset],
            previewResultByID: [
                editedLiveUUID: PhotoPreviewRenderResult(jpegData: Data([0xFF, 0xD8, 0x01, 0xFF, 0xD9]), degraded: true)
            ]
        )
    }

    static func makeService(config: PhotosDiscoveryConfig, engine: any PhotosLibraryEngine) -> PhotosService {
        PhotosService(
            discoveryConfig: config,
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0),
            libraryEngine: engine
        )
    }

    static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
