@testable import CobblePhotos
import Foundation
import SmithCore
import SQLite3
import Testing

@Suite("Photos End-of-Charter adjustmentTimestamp and scoped enrichment")
struct PhotosEndOfCharterTests {
    @Test("Photos query exposes ZADJUSTMENTTIMESTAMP when set and scopes paged batch enrichment accurately")
    func adjustmentTimestampAndScopedEnrichment() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-photos-eoc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let library = try Self.makeSeededLibrary(in: dir)
        let service = PhotosService()
        let page1 = try service.query(PhotosQueryRequest(
            libraryPath: library.path, limit: 1, includeSearchLabels: true, view: .full
        ))
        #expect(page1.results.count == 1)
        #expect(page1.outcome.nextCursor != nil)
        let first = try #require(page1.results.first)
        #expect(first.id == "11111111-1111-4111-8111-111111111111")
        #expect(first.isEdited)
        #expect(first.adjustmentTimestamp == Date(timeIntervalSinceReferenceDate: 786_245_000))
        #expect(first.albums == ["Trips"])

        let page2 = try service.query(PhotosQueryRequest(
            libraryPath: library.path, limit: 1, cursor: page1.outcome.nextCursor,
            includeSearchLabels: true, view: .full
        ))
        #expect(page2.results.count == 1)
        #expect(page2.outcome.nextCursor == nil)
        let second = try #require(page2.results.first)
        #expect(second.id == "22222222-2222-4222-8222-222222222222")
        #expect(!second.isEdited)
        #expect(second.adjustmentTimestamp == nil)
        #expect(second.albums.isEmpty)
    }

    private static func makeSeededLibrary(in dir: URL) throws -> URL {
        let library = try PhotosSQLiteTestBuilder.makeLibraryBundle(in: dir, band: .band270)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: library.appendingPathComponent("database/Photos.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band270, seed: SyntheticAssetSeed(
            primaryKey: 1, uuid: "11111111-1111-4111-8111-111111111111",
            filename: "IMG_0001.HEIC", originalFilename: "IMG_0001.HEIC",
            dateCreated: 786_240_100, adjustmentsState: 2, caption: "Edited sunset"
        ))
        try PhotosSQLiteTestBuilder.insertAsset(handle, band: .band270, seed: SyntheticAssetSeed(
            primaryKey: 2, uuid: "22222222-2222-4222-8222-222222222222",
            filename: "IMG_0002.HEIC", originalFilename: "IMG_0002.HEIC",
            dateCreated: 786_240_000, adjustmentsState: 0, caption: "Unedited harbor"
        ))
        try PhotosSQLiteTestBuilder.exec(handle, "UPDATE ZASSET SET ZADJUSTMENTTIMESTAMP = 786245000.0 WHERE Z_PK = 1;")
        try PhotosSQLiteTestBuilder.insertUserAlbum(handle, band: .band270, seed: SyntheticUserAlbumSeed(
            primaryKey: 10, uuid: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", title: "Trips", assetPrimaryKeys: [1]
        ))
        return library
    }
}
