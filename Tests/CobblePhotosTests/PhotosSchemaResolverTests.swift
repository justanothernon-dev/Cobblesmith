import Foundation
import SmithCore
import CobblePhotos
import SQLite3
import Testing

extension CobblePhotosSuite.PhotosSchemaResolverTests {
    func withLibrary(
        band: SyntheticPhotosSchemaBand = .band261, _ body: (URL, OpaquePointer, PhotosService) throws -> Void
    ) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, band: band)
        let path = bundle.appendingPathComponent("database/Photos.sqlite").path
        let database = try PhotosSQLiteTestBuilder.openReadWrite(path: path)
        defer { sqlite3_close(database) }
        try body(bundle, database, PhotosService(
            discoveryConfig: .init(homeDirectory: root, spotlightLibraryPaths: [])
        ))
    }

    func withAsyncLibrary(
        band: SyntheticPhotosSchemaBand = .band261,
        _ body: (URL, OpaquePointer, PhotosService) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, band: band)
        let path = bundle.appendingPathComponent("database/Photos.sqlite").path
        let database = try PhotosSQLiteTestBuilder.openReadWrite(path: path)
        defer { sqlite3_close(database) }
        try await body(bundle, database, PhotosService(
            discoveryConfig: .init(homeDirectory: root, spotlightLibraryPaths: [])
        ))
    }

    @Test("A burst without a visible pick falls back deterministically, counting hidden but excluding trash")
    func burstFallback() throws {
        try withLibrary { library, database, service in
            for index in 1...4 {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                    primaryKey: index, uuid: "FRAME-\(index)", filename: "frame.jpg", originalFilename: "frame.jpg",
                    hidden: index == 3 ? 1 : 0, trashedState: index == 4 ? 1 : 0, avalancheUUID: "BURST",
                    avalanchePickType: index == 3 ? 4 : 2, originalFileSize: Int64(index)
                ))
            }
            let page = try service.query(.init(libraryPath: library.path))
            #expect(page.results.map(\.id) == ["FRAME-1"])
            #expect(page.results.first?.burstCount == 3)
            #expect(page.results.first?.location == nil)
            #expect(try service.query(.init(libraryPath: library.path, sort: .size)).results.map(\.id) == ["FRAME-1"])
            #expect(try service.query(.init(libraryPath: library.path, includeHidden: true)).results.map(\.id)
                    == ["FRAME-3"])
        }
    }

    @Test("A missing database returns not_found without creating a file")
    func missingDatabase() throws {
        try withLibrary { library, _, service in
            let missing = library.appendingPathComponent("Absent.photoslibrary")
            do {
                _ = try service.query(.init(libraryPath: missing.path))
                Issue.record("Expected a missing Photo Library error")
            } catch let error as SmithError {
                #expect(error.exitCode == .notFound)
                #expect(!FileManager.default.fileExists(atPath: missing.path))
            }
        }
    }

    @Test("The newest metadata row controls model selection even when an older row is supported")
    func newestModelWins() throws {
        try withLibrary { library, database, service in
            try PhotosSQLiteTestBuilder.exec(database, "INSERT INTO Z_METADATA (Z_VERSION, Z_PLIST) VALUES (2, X'00')")
            do {
                _ = try service.albums(libraryPath: library.path)
                Issue.record("Expected the malformed latest metadata to be rejected")
            } catch let error as SmithError {
                #expect(error.code == "unsupported_photos_schema")
            }
        }
    }

    @Test("The original resource supplies its compact UTI when the asset has no UTI")
    func originalResourceUTI() throws {
        try withLibrary { library, database, service in
            try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                primaryKey: 1, uuid: "RAW-ASSET", filename: "original.dng", originalFilename: "original.dng"
            ))
            try PhotosSQLiteTestBuilder.exec(database, """
                UPDATE ZASSET SET ZUNIFORMTYPEIDENTIFIER = NULL;
                INSERT INTO ZINTERNALRESOURCE (ZASSET, ZDATASTORESUBTYPE, ZCOMPACTUTI) VALUES (1, 1, '9');
                """)
            let asset = try service.get(id: "raw-asset", libraryPath: library.path).results.first
            #expect(asset?.uti == "com.adobe.raw-image")
            #expect(asset?.subtypes.contains("raw") == true)
        }
    }

    @Test("Conflicting keyword relationships fail closed even if one matches the entity registry")
    func ambiguousKeywordColumn() throws {
        try withLibrary { library, database, service in
            try PhotosSQLiteTestBuilder.exec(database, "ALTER TABLE Z_1KEYWORDS ADD COLUMN Z_99KEYWORDS INTEGER")
            do {
                _ = try service.query(.init(libraryPath: library.path))
                Issue.record("Expected conflicting keyword columns to fail closed")
            } catch let error as SmithError {
                #expect(error.code == "unsupported_photos_schema")
            }
        }
    }

    @Test("The cursor survives deletion before a tied capture date and continues through undated assets")
    func keysetPagination() throws {
        try withLibrary { library, database, service in
            for index in 1...5 {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                    primaryKey: index, uuid: "item-\(index)", filename: "item.jpg", originalFilename: "item.jpg"
                ))
            }
            try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZASSET SET ZDATECREATED = NULL WHERE Z_PK >= 4")
            let first = try service.query(.init(libraryPath: library.path, limit: 2))
            #expect(first.results.map(\.id) == ["ITEM-1", "ITEM-2"])
            try PhotosSQLiteTestBuilder.exec(database, "DELETE FROM ZASSET WHERE Z_PK = 1")
            let second = try service.query(.init(libraryPath: library.path, limit: 2, cursor: first.outcome.nextCursor))
            #expect(second.results.map(\.id) == ["ITEM-3", "ITEM-4"])
            let last = try service.query(.init(libraryPath: library.path, cursor: second.outcome.nextCursor))
            #expect(last.results.map(\.id) == ["ITEM-5"])
            #expect(last.outcome.nextCursor == nil)
        }
    }
}
