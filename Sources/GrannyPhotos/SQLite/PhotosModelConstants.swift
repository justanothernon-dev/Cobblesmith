// Copyright (c) 2019-2026 Rhet Turnbull
// Asset subtype and burst pick codes follow osxphotos (MIT).
import Foundation
import GrannyCore

/// Core Data stores capture times relative to 2001 and these subtype and pick codes across both model families.
enum PhotosModelConstants {
    static let defaultPageLimit = 25
    static let sort = "a.ZDATECREATED DESC, a.ZUUID ASC"
    static let originalFileSize = "x.ZORIGINALFILESIZE"
    static let burstPick = "(ZAVALANCHEPICKTYPE = 0 OR (ZAVALANCHEPICKTYPE & 28) != 0)"
    static let mediaSubtypes = [
        1: PhotoMediaFilter.panorama, 2: .live, 10: .screenshot, 101: .slomo, 102: .timelapse, 103: .screenRecording
    ]

    static func assetScope(bundleScope: String, savedAssetType: String, collectionShare: String) -> String {
        """
        CASE
          WHEN \(bundleScope) = 2 OR \(savedAssetType) = 4 OR \(collectionShare) IS NOT NULL
            THEN '\(PhotoAssetScope.sharedAlbum.rawValue)'
          WHEN \(bundleScope) = 3 OR \(savedAssetType) = 12 THEN '\(PhotoAssetScope.syndicated.rawValue)'
          ELSE '\(PhotoAssetScope.personal.rawValue)'
        END
        """
    }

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

extension PhotoQuerySort {
    var orderBy: String {
        switch self {
        case .date: PhotosModelConstants.sort
        case .size: "\(PhotosModelConstants.originalFileSize) DESC, \(PhotosModelConstants.sort)"
        }
    }
}

/// Continuation in SQLite order, including assets without a date or known file size.
struct PhotoPageCursor: Codable {
    let sort: PhotoQuerySort
    let size: Int64?
    let date: Double?
    let uuid: String

    init(row: PhotoSQLRow, sort: PhotoQuerySort) throws {
        guard let uuid = row.string("ZUUID") else { throw PhotosSchemaResolver.unsupported("Missing asset UUID.") }
        self.sort = sort
        size = sort == .size ? row.integer64("ZORIGINALFILESIZE") : nil
        date = row.number("ZDATECREATED")
        self.uuid = uuid
    }

    init(token: String, sort: PhotoQuerySort) throws {
        guard let data = Data(base64Encoded: token), let cursor = try? JSONDecoder().decode(Self.self, from: data),
              cursor.sort == sort, !cursor.uuid.isEmpty else {
            throw GrannyError(code: "invalid_cursor", message: "Use nextCursor with the previous page's sort order.",
                              exitCode: .usageError)
        }
        self = cursor
    }

    private enum CodingKeys: String, CodingKey {
        case sort, size, date, uuid
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        sort = fields.contains(.sort) ? try fields.decode(PhotoQuerySort.self, forKey: .sort) : .date
        guard fields.contains(.size) == (sort == .size) else {
            throw DecodingError.dataCorruptedError(forKey: .size, in: fields, debugDescription: "Invalid size key.")
        }
        size = try fields.decodeIfPresent(Int64.self, forKey: .size)
        date = try fields.decodeIfPresent(Double.self, forKey: .date)
        uuid = try fields.decode(String.self, forKey: .uuid)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        if sort == .size {
            try fields.encode(sort, forKey: .sort)
            try fields.encode(size, forKey: .size)
        }
        try fields.encodeIfPresent(date, forKey: .date)
        try fields.encode(uuid, forKey: .uuid)
    }

    func isAfter(_ cursor: Self) -> Bool {
        if size != cursor.size {
            guard let previous = cursor.size else { return false }
            return size.map { $0 < previous } ?? true
        }
        return switch (date, cursor.date) {
        case let (date?, previous?):
            date < previous || (date == previous && cursor.uuid.utf8.lexicographicallyPrecedes(uuid.utf8))
        case (nil, .some): true
        case (.some, nil): false
        case (nil, nil): cursor.uuid.utf8.lexicographicallyPrecedes(uuid.utf8)
        }
    }

    func token() throws -> String { try JSONEncoder().encode(self).base64EncodedString() }
}
