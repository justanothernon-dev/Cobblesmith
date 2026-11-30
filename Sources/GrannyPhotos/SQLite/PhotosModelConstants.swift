// Copyright (c) 2019-2026 Rhet Turnbull
// Asset subtype and burst pick codes follow osxphotos (MIT).
import Foundation
import GrannyCore

/// Core Data stores capture times relative to 2001 and these subtype and pick codes across both model families.
enum PhotosModelConstants {
    static let sort = "a.ZDATECREATED DESC, a.ZUUID ASC"
    static let burstPick = "(ZAVALANCHEPICKTYPE = 0 OR (ZAVALANCHEPICKTYPE & 28) != 0)"
    static let mediaSubtypes = [
        1: PhotoMediaFilter.panorama, 2: .live, 10: .screenshot, 101: .slomo, 102: .timelapse, 103: .screenRecording
    ]

    static func subtypes(_ row: PhotoSQLRow, uti: String?) -> [String] {
        var types = row.integer("ZKINDSUBTYPE").flatMap { mediaSubtypes[$0] }.map { [$0.rawValue] } ?? []
        if row.integer("ZCAMERACAPTUREDEVICE") == 1 { types.append(PhotoMediaFilter.selfie.rawValue) }
        if (row.integer("ZSPATIALTYPE") ?? 0) > 0 { types.append(PhotoMediaFilter.spatial.rawValue) }
        if uti?.contains("raw-image") == true || row.integer("hasRawAlternate") == 1 {
            types.append(PhotoMediaFilter.raw.rawValue)
        }
        return types
    }

    static func coordinate(_ row: PhotoSQLRow) -> PhotoCoordinate? {
        guard let lat = row.number("ZLATITUDE"), let lon = row.number("ZLONGITUDE") else { return nil }
        return PhotoCoordinate.validated(latitude: lat, longitude: lon)
    }
}

/// Continuation in the database's original sort order, including undated assets.
struct PhotoPageCursor: Codable {
    let date: Double?
    let uuid: String

    init(row: PhotoSQLRow) throws {
        guard let uuid = row.string("ZUUID") else { throw PhotosSchemaResolver.unsupported("Missing asset UUID.") }
        date = row.number("ZDATECREATED")
        self.uuid = uuid
    }

    init(token: String) throws {
        guard let data = Data(base64Encoded: token), let cursor = try? JSONDecoder().decode(Self.self, from: data),
              !cursor.uuid.isEmpty else {
            throw GrannyError(code: "invalid_cursor", message: "Use nextCursor from the previous page.",
                              exitCode: .usageError)
        }
        self = cursor
    }

    func isAfter(_ cursor: Self) -> Bool {
        switch (date, cursor.date) {
        case let (date?, previous?):
            date < previous || (date == previous && cursor.uuid.utf8.lexicographicallyPrecedes(uuid.utf8))
        case (nil, .some): true
        case (.some, nil): false
        case (nil, nil): cursor.uuid.utf8.lexicographicallyPrecedes(uuid.utf8)
        }
    }

    func token() throws -> String { try JSONEncoder().encode(self).base64EncodedString() }
}
