import Foundation

/// Export rendition variant for `cobble photos export --variant`.
public enum PhotoExportVariant: String, Codable, Sendable, Equatable, CaseIterable {
    case current
    case original
    case preview
}

/// Request options for `cobble photos export`.
public struct PhotosExportRequest: Sendable, Equatable {
    public let ids: [String]
    public let outputPath: String
    public let variant: PhotoExportVariant
    public let download: Bool
    public let timeoutSeconds: Double
    public let overwrite: Bool
    /// Longest-edge pixel bound for `preview` exports; `nil` keeps the default 2048 px.
    public let maxDimension: Int?

    public init(
        ids: [String],
        outputPath: String,
        variant: PhotoExportVariant = .current,
        download: Bool = false,
        timeoutSeconds: Double = 60.0,
        overwrite: Bool = false,
        maxDimension: Int? = nil
    ) {
        self.ids = ids
        self.outputPath = outputPath
        self.variant = variant
        self.download = download
        self.timeoutSeconds = timeoutSeconds
        self.overwrite = overwrite
        self.maxDimension = maxDimension
    }
}

/// Single exported file verified on disk with size and SHA-256 digest.
public struct PhotoExportedFile: Codable, Sendable, Equatable {
    public let role: String
    public let path: String
    public let byteCount: Int64
    public let sha256: String

    public init(role: String, path: String, byteCount: Int64, sha256: String) {
        self.role = role
        self.path = path
        self.byteCount = byteCount
        self.sha256 = sha256
    }
}

/// Per-asset Write/Export Receipt returned by `cobble photos export`.
public struct PhotoExportReceipt: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let variant: PhotoExportVariant
    public let degraded: Bool?
    public let files: [PhotoExportedFile]

    public init(
        id: String,
        variant: PhotoExportVariant,
        degraded: Bool? = nil,
        files: [PhotoExportedFile]
    ) {
        self.id = id
        self.variant = variant
        self.degraded = degraded
        self.files = files
    }
}

/// Duplicate match tier when `cobble photos import` skips an existing Media Asset.
public enum PhotoDuplicateMatchKind: String, Codable, Sendable, Equatable {
    case sha256
    case metadata
}

/// Outcome of a single logical capture unit during `cobble photos import`.
public enum PhotoImportStatus: String, Codable, Sendable, Equatable {
    case imported
    case skipped
}

/// Request options for `cobble photos import`.
public struct PhotosImportRequest: Sendable, Equatable {
    public let paths: [String]
    public let album: String?
    public let noPair: Bool
    public let allowDuplicate: Bool

    public init(
        paths: [String],
        album: String? = nil,
        noPair: Bool = false,
        allowDuplicate: Bool = false
    ) {
        self.paths = paths
        self.album = album
        self.noPair = noPair
        self.allowDuplicate = allowDuplicate
    }
}

/// Write Receipt for one logical capture unit in `cobble photos import`.
public struct PhotoImportReceipt: Encodable, Sendable, Equatable {
    public let status: PhotoImportStatus
    public let unitKind: String
    public let sourcePaths: [String]
    public let id: String?
    public let albumId: String?
    public let duplicateOf: String?
    public let matchKind: PhotoDuplicateMatchKind?

    private enum CodingKeys: String, CodingKey {
        case status, unitKind, sourcePaths, id, albumId, duplicateOf, matchKind
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(status, forKey: .status)
        try box.encode(unitKind, forKey: .unitKind)
        if !sourcePaths.isEmpty { try box.encode(sourcePaths, forKey: .sourcePaths) }
        try box.encodeIfPresent(id, forKey: .id)
        try box.encodeIfPresent(albumId, forKey: .albumId)
        try box.encodeIfPresent(duplicateOf, forKey: .duplicateOf)
        try box.encodeIfPresent(matchKind, forKey: .matchKind)
    }
}

/// Mutable metadata fields accepted by repeatable `cobble photos update --clear`.
public enum PhotoClearableField: String, Codable, Sendable, Equatable, CaseIterable {
    case location
    case caption
    case keywords
    case rating
}

/// Snapshot of mutable Media Asset fields before and after `cobble photos update`.
public struct PhotoEditableSnapshot: Encodable, Sendable, Equatable {
    public static let empty = Self(isFavorite: false, isHidden: false, creationDate: nil, location: nil,
                                   caption: nil, rating: nil, keywords: [])

    public let isFavorite: Bool
    public let isHidden: Bool
    public let creationDate: Date?
    public let location: PhotoCoordinate?
    public let caption: String?
    public let rating: Int?
    public let keywords: [String]

    private enum CodingKeys: String, CodingKey {
        case isFavorite, isHidden, creationDate, location, caption, rating, keywords
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        if isFavorite { try box.encode(true, forKey: .isFavorite) }
        if isHidden { try box.encode(true, forKey: .isHidden) }
        try box.encodeIfPresent(creationDate, forKey: .creationDate)
        try box.encodeIfPresent(location, forKey: .location)
        try box.encodeIfPresent(caption, forKey: .caption)
        try box.encodeIfPresent(rating, forKey: .rating)
        if !keywords.isEmpty { try box.encode(keywords, forKey: .keywords) }
    }
}

/// Validated changes to the editable metadata of one Media Asset.
public struct PhotoEditPatch: Sendable, Equatable {
    public let favorite: Bool?
    public let hidden: Bool?
    public let creationDate: Date?
    public let location: PhotoCoordinate?
    public let clearLocation: Bool
    public let caption: String?
    public let clearCaption: Bool
    public let rating: Int?
    public let addKeywords: [String]
    public let removeKeywords: [String]
    public let clearKeywords: Bool

    public init(
        favorite: Bool? = nil, hidden: Bool? = nil, creationDate: String? = nil,
        location: String? = nil, clearLocation: Bool = false,
        caption: String? = nil, clearCaption: Bool = false, rating: Int? = nil,
        clearRating: Bool = false,
        addKeywords: [String] = [], removeKeywords: [String] = [], clearKeywords: Bool = false
    ) throws {
        guard caption == nil || !clearCaption else {
            throw PhotosErrorTranslator.usage("Use only one of --caption and --clear caption.")
        }
        guard location == nil || !clearLocation else {
            throw PhotosErrorTranslator.usage("Use only one of --location and --clear location.")
        }
        guard rating == nil || !clearRating else {
            throw PhotosErrorTranslator.usage("Use only one of --rating and --clear rating.")
        }
        let resolvedRating = clearRating ? 0 : rating
        if let resolvedRating, !(0...5).contains(resolvedRating) {
            throw PhotosErrorTranslator.usage("Supply a --rating from 0 through 5.")
        }
        self.favorite = favorite
        self.hidden = hidden
        self.creationDate = try creationDate.map(Self.parseDate)
        self.location = try location.map { value in
            guard let coordinate = PhotoCoordinate.parse(value) else {
                throw PhotosErrorTranslator.usage("Supply --location as latitude,longitude in degrees.")
            }
            return coordinate
        }
        self.clearLocation = clearLocation
        self.caption = caption
        self.clearCaption = clearCaption
        self.rating = resolvedRating
        self.addKeywords = addKeywords
        self.removeKeywords = removeKeywords
        self.clearKeywords = clearKeywords
        guard favorite != nil || hidden != nil || creationDate != nil || location != nil || clearLocation
                || caption != nil || clearCaption || resolvedRating != nil || editsKeywords else {
            throw PhotosErrorTranslator.usage("Specify at least one field to update.")
        }
    }

    public init(item: PhotosBatchEditItem) throws {
        guard item.caption != "" else {
            throw PhotosErrorTranslator.usage("Use \"clearCaption\": true to clear an empty caption.")
        }
        let add = item.addKeywords ?? []
        let remove = item.removeKeywords ?? []
        guard item.clearKeywords != true || (add.isEmpty && remove.isEmpty) else {
            throw PhotosErrorTranslator.usage("Cannot combine \"clearKeywords\" with keywords to add or remove.")
        }
        try self.init(favorite: item.favorite, hidden: item.hidden, creationDate: item.creationDate,
                      location: item.location, clearLocation: item.clearLocation == true, caption: item.caption,
                      clearCaption: item.clearCaption == true, rating: item.rating, addKeywords: add,
                      removeKeywords: remove, clearKeywords: item.clearKeywords == true)
    }

    private static func parseDate(_ value: String) throws -> Date {
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: value) { return date }
        parser.formatOptions.insert(.withFractionalSeconds)
        guard let date = parser.date(from: value) else {
            throw PhotosErrorTranslator.usage("Supply --date as an ISO 8601 timestamp.")
        }
        return date
    }

    private var editsKeywords: Bool { clearKeywords || !addKeywords.isEmpty || !removeKeywords.isEmpty }
}

extension PhotoEditPatch {
    func receipt(for asset: PhotoEngineAssetRecord) -> PhotoEditReceipt {
        let before = asset.snapshot
        var keywords = clearKeywords ? [] : before.keywords
        keywords.removeAll { removeKeywords.contains($0) }
        for keyword in addKeywords where !keywords.contains(keyword) { keywords.append(keyword) }
        let after = PhotoEditableSnapshot(
            isFavorite: favorite ?? before.isFavorite, isHidden: hidden ?? before.isHidden,
            creationDate: creationDate ?? before.creationDate,
            location: clearLocation ? nil : location ?? before.location,
            caption: clearCaption || caption == "" ? nil : caption ?? before.caption,
            rating: rating == 0 ? nil : rating ?? before.rating, keywords: keywords
        )
        return PhotoEditReceipt(id: asset.id, changedFields: differences(before, after),
                                before: before, after: after)
    }

    /// A concurrent edit to a field outside this patch does not invalidate the write.
    func verified(actual: PhotoEditableSnapshot, against expected: PhotoEditableSnapshot) -> Bool {
        differences(actual, expected).isEmpty
    }

    private func differences(_ lhs: PhotoEditableSnapshot, _ rhs: PhotoEditableSnapshot) -> [String] {
        var fields: [String] = []
        if favorite != nil, lhs.isFavorite != rhs.isFavorite { fields.append("favorite") }
        if hidden != nil, lhs.isHidden != rhs.isHidden { fields.append("hidden") }
        if creationDate != nil, lhs.creationDate != rhs.creationDate { fields.append("creationDate") }
        if clearLocation || location != nil, lhs.location != rhs.location { fields.append("location") }
        if clearCaption || caption != nil, lhs.caption != rhs.caption { fields.append("caption") }
        if rating != nil, lhs.rating != rhs.rating { fields.append("rating") }
        if editsKeywords, Set(lhs.keywords) != Set(rhs.keywords) { fields.append("keywords") }
        return fields
    }
}

/// Write Receipt for `cobble photos update`.
public struct PhotoEditReceipt: Encodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let changedFields: [String]
    public let before: PhotoEditableSnapshot
    public let after: PhotoEditableSnapshot

    private enum CodingKeys: String, CodingKey { case id, changedFields, before, after }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        if !changedFields.isEmpty { try box.encode(changedFields, forKey: .changedFields) }
        try box.encode(before, forKey: .before)
        try box.encode(after, forKey: .after)
    }
}

/// Write Receipt for `cobble photos album <create|add|remove>`.
public struct PhotoAlbumWriteReceipt: Encodable, Sendable, Equatable, Identifiable {
    public let action: String
    public let id: String
    public let title: String
    public let addedIds: [String]
    public let alreadyPresentIds: [String]
    public let removedIds: [String]
    public let notPresentIds: [String]

    private enum CodingKeys: String, CodingKey {
        case action, id, title, addedIds, alreadyPresentIds, removedIds, notPresentIds
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(action, forKey: .action)
        try box.encode(id, forKey: .id)
        try box.encode(title, forKey: .title)
        if !addedIds.isEmpty { try box.encode(addedIds, forKey: .addedIds) }
        if !alreadyPresentIds.isEmpty { try box.encode(alreadyPresentIds, forKey: .alreadyPresentIds) }
        if !removedIds.isEmpty { try box.encode(removedIds, forKey: .removedIds) }
        if !notPresentIds.isEmpty { try box.encode(notPresentIds, forKey: .notPresentIds) }
    }
}
