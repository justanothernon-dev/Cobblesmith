import Foundation
import GrannyCore
@testable import GrannyPhotos
import Testing

@Suite("Photos export path safety and staging")
struct PhotosExportUnitTests {
    private static let assetUUID = "72000000-0000-0000-0000-000000000001"

    @Test("Refuses empty paths and protected Apple containers, including through a symlinked parent")
    func protectedDestinations() throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("Pictures/Photos Library.photoslibrary", isDirectory: true)
        let groupContainers = root.appendingPathComponent("Library/Group Containers", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: groupContainers, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("innocent-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: groupContainers)

        func code(_ path: String) -> String? {
            do {
                _ = try PhotosPathSafety.validatedOutputDirectory(path, homeDirectory: root, systemLibrary: library)
                return nil
            } catch let error as GrannyError {
                return error.code
            } catch {
                return "unexpected"
            }
        }
        #expect(code("  ") == "invalid_output_path")
        #expect(code(root.appendingPathComponent("Library/Messages/out").path) == "protected_output_path")
        #expect(code(link.appendingPathComponent("exports").path) == "protected_output_path")
        #expect(code(library.appendingPathComponent("resources/x").path) == "protected_output_path")
        #expect(code(root.appendingPathComponent("exports").path) == nil)
        #expect(PhotosPathSafety.sanitizeFilename("../a/b:c") == "_._a_b_c")
    }

    @Test("Missing Media Asset IDs fail with not_found before writing anything")
    func missingAssetIsNotFound() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = try Self.makeService(root: root, engine: FixturePhotosLibraryEngine())
        let outDir = root.appendingPathComponent("out")
        do {
            _ = try await service.export(PhotosExportRequest(ids: [Self.assetUUID], outputPath: outDir.path))
            Issue.record("Expected not_found")
        } catch let error as GrannyError {
            #expect(error.code == "not_found")
            #expect(error.exitCode == .notFound)
        }
        #expect(!FileManager.default.fileExists(atPath: outDir.path))
    }

    @Test("Unedited current export writes owner-only originals and leaves no staging files after a failure")
    func stagingPermissionsAndCleanup() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = PhotoEngineAssetRecord(id: Self.assetUUID, resources: [
            PhotoEngineResourceDescriptor(
                resourceId: "r1", role: "photo", filename: "IMG_0001.JPG", uti: "public.jpeg"
            ),
            PhotoEngineResourceDescriptor(resourceId: "r2", role: "raw_alternate", filename: "IMG_0001.DNG",
                                          uti: "com.adobe.raw-image")
        ])
        let engine = FixturePhotosLibraryEngine(assets: [asset])
        let service = try Self.makeService(root: root, engine: engine)
        let outDir = root.appendingPathComponent("out")

        let output = try await service.export(PhotosExportRequest(ids: [Self.assetUUID], outputPath: outDir.path))
        let file = try #require(output.results.first?.files.first)
        #expect(output.results.first?.files.map(\.role) == ["photo"])
        #expect(output.meta.isSystemLibrary == true)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        engine.simulatedErrorByAssetID[Self.assetUUID] = NSError(domain: "fixture", code: 1)
        await #expect(throws: (any Error).self) {
            _ = try await service.export(PhotosExportRequest(
                ids: [Self.assetUUID], outputPath: outDir.path, variant: .original, overwrite: true
            ))
        }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: outDir.path)
        #expect(leftovers == ["IMG_0001.JPG"])
    }

    private static func makeService(root: URL, engine: FixturePhotosLibraryEngine) throws -> PhotosService {
        let pictures = root.appendingPathComponent("Pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        _ = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: pictures, name: "Photos Library.photoslibrary")
        return PhotosService(
            discoveryConfig: PhotosDiscoveryConfig(homeDirectory: root, spotlightLibraryPaths: []),
            operatingSystemVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
            libraryEngine: engine
        )
    }

    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-export-unit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
