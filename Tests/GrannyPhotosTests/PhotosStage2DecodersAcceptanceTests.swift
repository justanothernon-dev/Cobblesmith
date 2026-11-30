import Foundation
import GrannyCore
import GrannyPhotos
import SQLite3
import Testing

@Suite("Photos Stage 2 People, Pets, Places, Shared Albums, and Search Labels Acceptance")
struct PhotosStage2DecodersAcceptanceTests {
    @Test("People lists named humans and pets with distinct namesakes, hidden policy, and orientation 1-8 boxes")
    func peoplePetsAndOrientationsOneToEight() throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "granny-s2-people")
        defer { try? FileManager.default.removeItem(at: root) }

        let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: root, name: "People.photoslibrary")
        try Stage2DecoderSupport.seedPeoplePetsAndOrientations(in: bundle)
        let service = Stage2DecoderSupport.makeService(home: root)

        let peopleOut = try service.people(libraryPath: bundle.path)
        #expect(peopleOut.results.count == 3)
        let alexEntries = peopleOut.results.filter { $0.displayName == "Alex Rivera" }
        #expect(alexEntries.count == 2)
        #expect(Set(alexEntries.map(\.id)).count == 2)
        let dogEntry = try #require(peopleOut.results.first { $0.displayName == "Mochi" })
        #expect(dogEntry.detectionKind == .dog)
        #expect(dogEntry.isFavorite == true)
        #expect(dogEntry.assetCount == 1)

        let peopleWithHidden = try service.people(libraryPath: bundle.path, includeHidden: true)
        let dogWithHidden = try #require(peopleWithHidden.results.first { $0.displayName == "Mochi" })
        #expect(dogWithHidden.assetCount == 2)

        for orientation in 1...8 {
            let uuid = String(format: "61000000-0000-0000-0000-%012d", orientation)
            let detail = try service.get(id: uuid, libraryPath: bundle.path).results.first
            let detected = try #require(detail?.persons.first)
            let box = try #require(detected.faceBox)
            #expect(box.originX >= 0.0 && box.originX <= 1.0)
            #expect(box.originY >= 0.0 && box.originY <= 1.0)
            #expect(box.width > 0.0 && box.height > 0.0)
        }

        let petAsset = try service.get(
            id: "61000000-0000-0000-0000-000000000099", libraryPath: bundle.path
        ).results.first
        #expect(petAsset?.persons.first?.bodyBox != nil)
        #expect(petAsset?.exif?.cameraModel == "SyntheticMirrorless R5")
        #expect(petAsset?.resources.isEmpty == false)
    }

    @Test("Saved places unarchive securely without network and Shared Albums work across macOS 26 and 27")
    func savedPlacesAndSharedAlbumsAcross26And27() throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "granny-s2-places-shared")
        defer { try? FileManager.default.removeItem(at: root) }

        for band in [SyntheticPhotosSchemaBand.band261, .band270] {
            let bundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
                in: root, name: "Shared-\(band.modelVersion).photoslibrary", band: band
            )
            try Stage2DecoderSupport.seedPlacesAndSharedAlbums(in: bundle, band: band)
            let service = Stage2DecoderSupport.makeService(home: root)

            let validAsset = try service.get(
                id: "62000000-0000-0000-0000-000000000001", libraryPath: bundle.path
            ).results.first
            #expect(validAsset?.place?.name == "Pier 57 Park")
            #expect(validAsset?.place?.locality == "Coastal City")
            #expect(validAsset?.sharedComments.count == 2)
            #expect(validAsset?.sharedComments.contains { $0.isLike } == true)
            #expect(validAsset?.sharedComments.contains { $0.text == "Love this harbor light!" } == true)

            let badArchiveAsset = try service.get(
                id: "62000000-0000-0000-0000-000000000002", libraryPath: bundle.path
            ).results.first
            #expect(badArchiveAsset?.place == nil)

            let albums = try service.albums(libraryPath: bundle.path)
            let shared = try #require(albums.results.first { $0.kind == .shared })
            #expect(shared.title == "Family Crew")
            #expect(shared.assetCount == 1)

            let filtered = try service.query(PhotosQueryRequest(
                libraryPath: bundle.path, place: "Coastal", near: "40.7128,-74.0060", radiusKm: 5.0
            ))
            #expect(filtered.results.map(\.id) == ["62000000-0000-0000-0000-000000000001"])
        }
    }

    @Test("Search labels decode psi.sqlite (26) and leo.sqlite (27), omit placeholders, and warn when missing")
    func psiAndLeoSearchLabelsAndGracefulDegradation() throws {
        let root = try Stage2DecoderSupport.makeTempDir(prefix: "granny-s2-labels")
        defer { try? FileManager.default.removeItem(at: root) }

        let psiUUID = "F3000000-8888-4444-9999-ABCDEF012345"
        let psiBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: root, name: "PSI26.photoslibrary", band: .band261
        )
        try Stage2DecoderSupport.seedSingleAsset(in: psiBundle, band: .band261, uuid: psiUUID)
        try SyntheticSearchAndPlaceGenerator.createPSISearchDatabase(in: psiBundle, entries: [
            PSIEntry(assetUUID: psiUUID, category: 1500, text: "Lighthouse"),
            PSIEntry(assetUUID: psiUUID, category: 1510, text: "Ocean Sunset"),
            PSIEntry(assetUUID: psiUUID, category: 1520, text: "Cape Beacon")
        ])

        let service = Stage2DecoderSupport.makeService(home: root)
        let psiDetail = try service.get(id: psiUUID, libraryPath: psiBundle.path)
        #expect(psiDetail.results.first?.searchLabels?.labels == ["Lighthouse"])
        #expect(psiDetail.results.first?.searchLabels?.richLabels == ["Ocean Sunset"])
        #expect(psiDetail.results.first?.searchLabels?.landmarks == ["Cape Beacon"])
        let psiQuery = try service.query(PhotosQueryRequest(libraryPath: psiBundle.path, label: "lighthouse"))
        #expect(psiQuery.results.count == 1)

        let leoUUID = "64000000-1111-2222-3333-444455556666"
        let leoBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: root, name: "LEO27.photoslibrary", band: .band270
        )
        try Stage2DecoderSupport.seedSingleAsset(in: leoBundle, band: .band270, uuid: leoUUID)
        let packed = SyntheticSearchAndPlaceGenerator.packLexemeIDs([10, 20, 30, 40], trailingExtraByte: 0xAA)
        try SyntheticSearchAndPlaceGenerator.createLEOSearchDatabase(
            in: leoBundle,
            lexicon: [
                LEOLexeme(lexemeID: 10, category: 4000, content: "Sailboat"),
                LEOLexeme(lexemeID: 20, category: 4010, content: "Regatta"),
                LEOLexeme(lexemeID: 30, category: 4020, content: "Harbor Bridge"),
                LEOLexeme(lexemeID: 40, category: 4000, content: "PGPlaceParkSearchableText")
            ],
            items: [(leoUUID, packed)]
        )
        let leoDetail = try service.get(id: leoUUID, libraryPath: leoBundle.path)
        #expect(leoDetail.results.first?.searchLabels?.labels == ["Sailboat"])
        #expect(leoDetail.results.first?.searchLabels?.landmarks == ["Harbor Bridge"])
        #expect(leoDetail.results.first?.searchLabels?.labels.contains("PGPlaceParkSearchableText") != true)

        let missingSearchBundle = try PhotosSQLiteTestBuilder.makeLibraryBundle(
            in: root, name: "NoSearchIndex.photoslibrary", band: .band261
        )
        try Stage2DecoderSupport.seedSingleAsset(in: missingSearchBundle, band: .band261, uuid: leoUUID)
        let degradedGet = try service.get(id: leoUUID, libraryPath: missingSearchBundle.path)
        #expect(degradedGet.results.count == 1)
        #expect(!degradedGet.meta.warnings.isEmpty)
    }
}
