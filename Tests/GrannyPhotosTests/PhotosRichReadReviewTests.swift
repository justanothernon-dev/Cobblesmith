import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing

@Suite("Photo Library rich read review regressions")
struct PhotosRichReadReviewTests {
    private func withLibrary(_ body: (URL, OpaquePointer, PhotosService) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root)
        let database = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(database) }
        try body(library, database, PhotosService(
            discoveryConfig: .init(homeDirectory: root, spotlightLibraryPaths: []),
            operatingSystemVersion: .init(majorVersion: 26, minorVersion: 0, patchVersion: 0)
        ))
    }

    @Test("Required face, person, and share relationships fail closed", arguments: [
        "ALTER TABLE ZDETECTEDFACE DROP COLUMN ZASSETFORFACE",
        "ALTER TABLE ZPERSON DROP COLUMN ZFULLNAME",
        "DELETE FROM Z_PRIMARYKEY WHERE Z_NAME = 'CollectionShare'"
    ])
    func missingRelationship(_ change: String) throws {
        try withLibrary { library, database, service in
            try PhotosSQLiteTestBuilder.exec(database, change)
            do {
                _ = try service.people(libraryPath: library.path)
                Issue.record("Expected schema validation to reject the missing relationship")
            } catch let error as GrannyError {
                #expect(error.code == "unsupported_photos_schema")
            }
        }
    }

    @Test func missingOptionalBodyGeometryPreservesPeople() throws {
        try withLibrary { library, database, service in
            try Stage2DecoderSupport.seedPeoplePetsAndOrientations(in: library)
            try PhotosSQLiteTestBuilder.exec(database, "ALTER TABLE ZDETECTEDFACE DROP COLUMN ZBODYWIDTH")
            #expect(try !service.people(libraryPath: library.path).results.isEmpty)
            let asset = try service.get(id: "61000000-0000-0000-0000-000000000099", libraryPath: library.path)
            let person = try #require(asset.results.first?.persons.first)
            #expect(person.bodyBox == nil)
        }
    }

    @Test("Explicit library discovery inspects the selected bundle and stamps its canonical path")
    func selectedLibrary() throws {
        try withLibrary { library, _, service in
            let output = try service.libraries(libraryPath: library.path)
            #expect(output.meta.libraryPath == library.resolvingSymlinksInPath().path)
            #expect(output.meta.isSystemLibrary == false)
            #expect(output.results.map(\.path) == [library.resolvingSymlinksInPath().path])
            #expect(output.results.first?.modelVersion == SyntheticPhotosSchemaBand.band261.modelVersion)
        }
    }

    @Test("RAW media includes an alternate original while retaining its JPEG primary UTI")
    func rawAlternate() throws {
        try withLibrary { library, database, service in
            for key in 1...3 {
                try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                    primaryKey: key, uuid: "CAPTURE-\(key)", filename: "capture.jpg",
                    originalFilename: "Capture.jpg", uti: "public.jpeg"
                ))
            }
            try PhotosSQLiteTestBuilder.exec(database, """
                INSERT INTO ZINTERNALRESOURCE (ZASSET, ZDATASTORESUBTYPE, ZCOMPACTUTI) VALUES
                  (1, 17, '9'), (2, 17, '_com.sony.arw-raw-image'), (3, 17, '1');
                """)
            let result = try service.query(.init(libraryPath: library.path, media: [.raw]))
            #expect(result.results.map(\.id) == ["CAPTURE-1", "CAPTURE-2"])
            #expect(result.results.allSatisfy { $0.uti == "public.jpeg" && $0.subtypes.contains("raw") })
        }
    }

    @Test("Shared Album owners and comment authors resolve from archived participant names")
    func sharedParticipantNames() throws {
        try withLibrary { library, database, service in
            try Stage2DecoderSupport.seedPlacesAndSharedAlbums(in: library, band: .band261)
            var name = PersonNameComponents()
            name.givenName = "Fixture"
            name.familyName = "Owner"
            let archive = try NSKeyedArchiver.archivedData(
                withRootObject: name as NSPersonNameComponents, requiringSecureCoding: true
            )
            let hex = archive.map { String(format: "%02x", $0) }.joined()
            try PhotosSQLiteTestBuilder.exec(database, "UPDATE ZSHAREPARTICIPANT SET ZNAMECOMPONENTS = X'\(hex)'")
            let album = try #require(service.albums(libraryPath: library.path).results.first { $0.kind == .shared })
            #expect(album.owner == "Fixture Owner")
            #expect(album.participants.map(\.name) == ["Fixture Owner"])
            let detail = try service.get(id: "62000000-0000-0000-0000-000000000001", libraryPath: library.path)
            #expect(detail.results.first?.sharedComments.map(\.author) == ["Fixture Owner", "Fixture Owner"])
        }
    }

    @Test("Available extended camera and video fields survive get")
    func extendedMetadata() throws {
        try withLibrary { library, database, service in
            try PhotosSQLiteTestBuilder.insertAsset(database, band: .band261, seed: .init(
                primaryKey: 1, uuid: "CAPTURE", filename: "clip.mov", originalFilename: "Clip.mov"
            ))
            try PhotosSQLiteTestBuilder.exec(database, """
                ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZEXPOSUREBIAS REAL;
                ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZWHITEBALANCE INTEGER;
                ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZSAMPLERATE INTEGER;
                ALTER TABLE ZEXTENDEDATTRIBUTES ADD COLUMN ZTRACKFORMAT INTEGER;
                INSERT INTO ZEXTENDEDATTRIBUTES (ZASSET, ZEXPOSUREBIAS, ZWHITEBALANCE, ZSAMPLERATE, ZTRACKFORMAT,
                  ZFLASHFIRED, ZFPS, ZCODEC) VALUES (1, -0.5, 1, 48000, 7, 0, 29.97, 'avc1');
                """)
            let detail = try service.get(id: "CAPTURE", libraryPath: library.path)
            let data = try JSONEncoder().encode(#require(detail.results.first?.exif))
            let exif = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(exif["exposureBias"] as? Double == -0.5)
            #expect(exif["whiteBalance"] as? Int == 1)
            #expect(exif["sampleRate"] as? Double == 48000)
            #expect(exif["trackFormat"] as? Int == 7)
            #expect(exif["flashFired"] as? Bool == false)
            #expect(exif["fps"] as? Double == 29.97)
            #expect(exif["codec"] as? String == "avc1")
        }
    }
}
