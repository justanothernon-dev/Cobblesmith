import Foundation
import GrannyPhotos
import SQLite3
import Testing

@Suite("Photos decoder regressions")
struct PhotosDecodersUnitTests {
    @Test("PSI reads signed UUID halves and NUL-terminated labels from an uncheckpointed WAL")
    func psiReadsWAL() throws {
        let uuid = "F3000000-8888-4444-9999-ABCDEF012345"
        let (root, library) = try fixture(band: .band261)
        defer { try? FileManager.default.removeItem(at: root) }
        try Stage2DecoderSupport.seedSingleAsset(in: library, band: .band261, uuid: uuid)
        try SyntheticSearchAndPlaceGenerator.createPSISearchDatabase(in: library, entries: [])
        let path = library.appendingPathComponent("database/search/psi.sqlite").path
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(path: path)
        defer { sqlite3_close(writer) }
        let (first, second) = try SyntheticSearchAndPlaceGenerator.splitUUIDIntoSignedHalves(uuid)
        try PhotosSQLiteTestBuilder.exec(writer, """
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            PRAGMA wal_checkpoint(TRUNCATE);
            BEGIN IMMEDIATE;
            INSERT INTO assets VALUES (1, \(first), \(second));
            INSERT INTO groups (rowid, category, content_string) VALUES
            (1, 1500, 'Telescope' || char(0)), (2, 1510, 'Night Sky'), (3, 1520, 'Summit Tower');
            INSERT INTO ga (groupid, assetid) VALUES (1, 1), (2, 1), (3, 1);
            COMMIT;
            """)
        let service = Stage2DecoderSupport.makeService(home: root)
        let detail = try service.get(id: uuid, libraryPath: library.path)
        #expect(detail.meta.warnings.isEmpty)
        #expect(detail.results.first?.searchLabels == PhotoSearchLabels(
            labels: ["Telescope"], richLabels: ["Night Sky"], landmarks: ["Summit Tower"]
        ))
        let query = try service.query(PhotosQueryRequest(libraryPath: library.path, label: "telescope"))
        #expect(query.results.map(\.id) == [uuid])
    }

    @Test("LEO filters labels before pagination and preserves total, UUID ties and undated assets")
    func leoCombinedQueryPagination() throws {
        let (root, library) = try fixture(band: .band270)
        defer { try? FileManager.default.removeItem(at: root) }
        let ids = (1...4).map { "710000AB-0000-0000-0000-00000000000\($0)" }
        try seedCandidates(in: library, ids: ids)
        try SyntheticSearchAndPlaceGenerator.createLEOSearchDatabase(
            in: library,
            lexicon: [
                LEOLexeme(lexemeID: 10, category: 4000, content: "Sailboat"),
                LEOLexeme(lexemeID: 20, category: 4010, content: "Tall Ship"),
                LEOLexeme(lexemeID: 30, category: 4020, content: "South Pier"),
                LEOLexeme(lexemeID: 40, category: 4000, content: "PGPlacePierSearchableText")
            ],
            items: ids.dropFirst().map {
                let lexemes = SyntheticSearchAndPlaceGenerator.packLexemeIDs([10, 20, 30, 40], trailingExtraByte: 1)
                return ($0.lowercased(), lexemes)
            }
        )
        let service = Stage2DecoderSupport.makeService(home: root)
        let detail = try service.get(id: ids[1], libraryPath: library.path)
        #expect(detail.results.first?.searchLabels == PhotoSearchLabels(
            labels: ["Sailboat"], richLabels: ["Tall Ship"], landmarks: ["South Pier"]
        ))
        var cursor: String?
        for expected in ids.dropFirst() {
            let output = try service.query(PhotosQueryRequest(
                libraryPath: library.path, album: "Synthetic Share", person: "Named Subject", label: "south pier",
                favorite: true, near: "0,179.9", radiusKm: 30, limit: 1, cursor: cursor
            ))
            #expect(output.results.map(\.id) == [expected])
            #expect(output.meta.total == 3)
            cursor = output.meta.nextCursor
        }
        #expect(cursor == nil)
    }

    @Test("An exclusively locked search index degrades get while keeping the asset")
    func busySearchIndex() throws {
        let uuid = "72000000-0000-0000-0000-000000000001"
        let (root, library) = try fixture(band: .band261)
        defer { try? FileManager.default.removeItem(at: root) }
        try Stage2DecoderSupport.seedSingleAsset(in: library, band: .band261, uuid: uuid)
        try SyntheticSearchAndPlaceGenerator.createPSISearchDatabase(in: library, entries: [])
        let path = library.appendingPathComponent("database/search/psi.sqlite").path
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(path: path)
        defer { sqlite3_close(writer) }
        try PhotosSQLiteTestBuilder.exec(writer, "PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE;")
        let detail = try Stage2DecoderSupport.makeService(home: root).get(id: uuid, libraryPath: library.path)
        #expect(detail.results.map(\.id) == [uuid])
        #expect(detail.results.first?.searchLabels == nil)
        #expect(detail.meta.warnings.count == 1)
    }

    @Test("Text can match a saved place and missing search remains an enrichment warning")
    func savedPlaceTextAndMissingSearch() throws {
        let (root, library) = try fixture(band: .band261)
        defer { try? FileManager.default.removeItem(at: root) }
        try Stage2DecoderSupport.seedPlacesAndSharedAlbums(in: library, band: .band261)
        let service = Stage2DecoderSupport.makeService(home: root)
        let album = try #require(service.albums(libraryPath: library.path).results.first { $0.kind == .shared })
        #expect(album.participants.first?.role == "owner")
        let output = try service.query(PhotosQueryRequest(
            libraryPath: library.path, text: "coastal", album: album.id, media: [.image]
        ))
        let id = try #require(output.results.first?.id)
        #expect(output.meta.total == 1)
        let detail = try service.get(id: id, libraryPath: library.path)
        #expect(detail.results.first?.place?.locality == "Coastal City")
        #expect(detail.results.first?.searchLabels == nil)
        #expect(detail.meta.warnings.count == 1)
    }

    @Test("All EXIF orientations yield the correct displayed center and swap body axes where required")
    func orientationGeometry() throws {
        let (root, library) = try fixture(band: .band261)
        defer { try? FileManager.default.removeItem(at: root) }
        try Stage2DecoderSupport.seedPeoplePetsAndOrientations(in: library)
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(writer) }
        try PhotosSQLiteTestBuilder.exec(writer, """
            UPDATE ZDETECTEDFACE SET ZCENTERX = 0.3, ZCENTERY = 0.6,
              ZBODYCENTERX = 0.3, ZBODYCENTERY = 0.6, ZBODYWIDTH = 0.2, ZBODYHEIGHT = 0.1 WHERE Z_PK <= 8;
            """)
        let centers = [(0.3, 0.4), (0.7, 0.4), (0.7, 0.6), (0.3, 0.6),
                       (0.4, 0.3), (0.4, 0.7), (0.6, 0.7), (0.6, 0.3)]
        let service = Stage2DecoderSupport.makeService(home: root)
        for (index, center) in centers.enumerated() {
            let id = String(format: "61000000-0000-0000-0000-%012d", index + 1)
            let detail = try service.get(id: id, libraryPath: library.path)
            let detection = try #require(detail.results.first?.persons.first)
            let face = try #require(detection.faceBox)
            let body = try #require(detection.bodyBox)
            for box in [face, body] {
                #expect(abs(box.originX + box.width / 2 - center.0) < 1e-9)
                #expect(abs(box.originY + box.height / 2 - center.1) < 1e-9)
            }
            #expect(abs(body.width - (index < 4 ? 0.2 : 0.1)) < 1e-9)
            #expect(abs(body.height - (index < 4 ? 0.1 : 0.2)) < 1e-9)
        }
    }

    private func fixture(band: SyntheticPhotosSchemaBand) throws -> (URL, URL) {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "granny-decoder-unit")
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "Fixture.photoslibrary", band: band)
        return (root, library)
    }

    private func seedCandidates(in library: URL, ids: [String]) throws {
        let band = SyntheticPhotosSchemaBand.band270
        let writer = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(writer) }
        try PhotosSQLiteTestBuilder.exec(writer, """
            INSERT INTO ZSHARE (Z_PK, Z_ENT, ZUUID, ZTITLE, ZTRASHEDSTATE)
            VALUES (10, \(band.collectionShareEnt), 'SR1', 'Synthetic Share', 0);
            INSERT INTO ZPERSON (Z_PK, ZPERSONUUID, ZFULLNAME, ZDETECTIONTYPE)
            VALUES (1, 'PS1', 'Named Subject', 1);
            """)
        for (index, id) in ids.enumerated() {
            let key = index + 1
            try PhotosSQLiteTestBuilder.insertAsset(writer, band: band, seed: SyntheticAssetSeed(
                primaryKey: key, uuid: id, filename: "FILE_\(key).JPG", originalFilename: "Asset_\(key).JPG",
                dateCreated: 786_300_000, favorite: 1, latitude: 0, longitude: -179.9
            ))
            try PhotosSQLiteTestBuilder.exec(writer, """
                UPDATE ZASSET SET ZCOLLECTIONSHARE = 10 WHERE Z_PK = \(key);
                INSERT INTO ZDETECTEDFACE (Z_PK, ZASSETFORFACE, ZPERSONFORFACE) VALUES (\(key), \(key), 1);
                """)
        }
        try PhotosSQLiteTestBuilder.exec(writer, "UPDATE ZASSET SET ZDATECREATED = NULL WHERE Z_PK = 4;")
    }
}
