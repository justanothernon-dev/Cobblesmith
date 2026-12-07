import Foundation
import SmithCore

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
    public let libraryPath: String?
    /// Longest-edge pixel bound for `preview` exports; `nil` keeps the default 2048 px.
    public let maxDimension: Int?

    public init(
        ids: [String],
        outputPath: String,
        variant: PhotoExportVariant = .current,
        download: Bool = false,
        timeoutSeconds: Double = 60.0,
        overwrite: Bool = false,
        libraryPath: String? = nil,
        maxDimension: Int? = nil
    ) {
        self.ids = ids
        self.outputPath = outputPath
        self.variant = variant
        self.download = download
        self.timeoutSeconds = timeoutSeconds
        self.overwrite = overwrite
        self.libraryPath = libraryPath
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
    public let downloadedFromCloud: Bool
    public let files: [PhotoExportedFile]

    public init(
        id: String,
        variant: PhotoExportVariant,
        degraded: Bool? = nil,
        downloadedFromCloud: Bool = false,
        files: [PhotoExportedFile]
    ) {
        self.id = id
        self.variant = variant
        self.degraded = degraded
        self.downloadedFromCloud = downloadedFromCloud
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
    case previewed
}

/// Request options for `cobble photos import`.
public struct PhotosImportRequest: Sendable, Equatable {
    public let paths: [String]
    public let album: String?
    public let noPair: Bool
    public let allowDuplicate: Bool
    public let dryRun: Bool
    public let libraryPath: String?

    public init(
        paths: [String],
        album: String? = nil,
        noPair: Bool = false,
        allowDuplicate: Bool = false,
        dryRun: Bool = false,
        libraryPath: String? = nil
    ) {
        self.paths = paths
        self.album = album
        self.noPair = noPair
        self.allowDuplicate = allowDuplicate
        self.dryRun = dryRun
        self.libraryPath = libraryPath
    }
}

/// Write Receipt for one logical capture unit in `cobble photos import`.
public struct PhotoImportReceipt: Codable, Sendable, Equatable {
    public let status: PhotoImportStatus
    public let unitKind: String
    public let sourcePaths: [String]
    public let id: String?
    public let albumId: String?
    public let duplicateOf: String?
    public let matchKind: PhotoDuplicateMatchKind?
    public let dryRun: Bool

    public init(
        status: PhotoImportStatus,
        unitKind: String,
        sourcePaths: [String],
        id: String? = nil,
        albumId: String? = nil,
        duplicateOf: String? = nil,
        matchKind: PhotoDuplicateMatchKind? = nil,
        dryRun: Bool = false
    ) {
        self.status = status
        self.unitKind = unitKind
        self.sourcePaths = sourcePaths
        self.id = id
        self.albumId = albumId
        self.duplicateOf = duplicateOf
        self.matchKind = matchKind
        self.dryRun = dryRun
    }

    private enum CodingKeys: String, CodingKey {
        case status, unitKind, sourcePaths, id, albumId, duplicateOf, matchKind, dryRun
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            status: try box.decode(PhotoImportStatus.self, forKey: .status),
            unitKind: try box.decode(String.self, forKey: .unitKind),
            sourcePaths: try box.decodeIfPresent([String].self, forKey: .sourcePaths) ?? [],
            id: try box.decodeIfPresent(String.self, forKey: .id),
            albumId: try box.decodeIfPresent(String.self, forKey: .albumId),
            duplicateOf: try box.decodeIfPresent(String.self, forKey: .duplicateOf),
            matchKind: try box.decodeIfPresent(PhotoDuplicateMatchKind.self, forKey: .matchKind),
            dryRun: try box.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        )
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
        if dryRun { try box.encode(true, forKey: .dryRun) }
    }
}

/// Snapshot of mutable Media Asset fields before and after `cobble photos edit`.
public struct PhotoEditableSnapshot: Codable, Sendable, Equatable {
    public let isFavorite: Bool
    public let isHidden: Bool
    public let creationDate: Date?
    public let location: PhotoCoordinate?
    public let caption: String?
    public let rating: Int?
    public let keywords: [String]

    public init(
        isFavorite: Bool = false,
        isHidden: Bool = false,
        creationDate: Date? = nil,
        location: PhotoCoordinate? = nil,
        caption: String? = nil,
        rating: Int? = nil,
        keywords: [String] = []
    ) {
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.creationDate = creationDate
        self.location = location
        self.caption = caption
        self.rating = rating
        self.keywords = keywords
    }

    private enum CodingKeys: String, CodingKey {
        case isFavorite, isHidden, creationDate, location, caption, rating, keywords
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isFavorite: try box.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
            isHidden: try box.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false,
            creationDate: try box.decodeIfPresent(Date.self, forKey: .creationDate),
            location: try box.decodeIfPresent(PhotoCoordinate.self, forKey: .location),
            caption: try box.decodeIfPresent(String.self, forKey: .caption),
            rating: try box.decodeIfPresent(Int.self, forKey: .rating),
            keywords: try box.decodeIfPresent([String].self, forKey: .keywords) ?? []
        )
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

/// Request options for `cobble photos edit`.
public struct PhotosEditRequest: Sendable, Equatable {
    public let ids: [String]
    public let title: String?
    public let favorite: Bool?
    public let hidden: Bool?
    public let creationDate: String?
    public let location: String?
    public let clearLocation: Bool
    public let caption: String?
    public let clearCaption: Bool
    public let rating: Int?
    public let addKeywords: [String]
    public let removeKeywords: [String]
    public let clearKeywords: Bool
    public let dryRun: Bool
    public let libraryPath: String?

    public init(
        ids: [String],
        title: String? = nil,
        favorite: Bool? = nil,
        hidden: Bool? = nil,
        creationDate: String? = nil,
        location: String? = nil,
        clearLocation: Bool = false,
        caption: String? = nil,
        clearCaption: Bool = false,
        rating: Int? = nil,
        addKeywords: [String] = [],
        removeKeywords: [String] = [],
        clearKeywords: Bool = false,
        dryRun: Bool = false,
        libraryPath: String? = nil
    ) {
        self.ids = ids
        self.title = title
        self.favorite = favorite
        self.hidden = hidden
        self.creationDate = creationDate
        self.location = location
        self.clearLocation = clearLocation
        self.caption = caption
        self.clearCaption = clearCaption
        self.rating = rating
        self.addKeywords = addKeywords
        self.removeKeywords = removeKeywords
        self.clearKeywords = clearKeywords
        self.dryRun = dryRun
        self.libraryPath = libraryPath
    }
}

/// Write Receipt for `cobble photos edit`.
public struct PhotoEditReceipt: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let dryRun: Bool
    public let changedFields: [String]
    public let before: PhotoEditableSnapshot
    public let after: PhotoEditableSnapshot

    public init(
        id: String,
        dryRun: Bool = false,
        changedFields: [String],
        before: PhotoEditableSnapshot,
        after: PhotoEditableSnapshot
    ) {
        self.id = id
        self.dryRun = dryRun
        self.changedFields = changedFields
        self.before = before
        self.after = after
    }

    private enum CodingKeys: String, CodingKey { case id, dryRun, changedFields, before, after }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try box.decode(String.self, forKey: .id),
            dryRun: try box.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false,
            changedFields: try box.decodeIfPresent([String].self, forKey: .changedFields) ?? [],
            before: try box.decode(PhotoEditableSnapshot.self, forKey: .before),
            after: try box.decode(PhotoEditableSnapshot.self, forKey: .after)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        if dryRun { try box.encode(true, forKey: .dryRun) }
        if !changedFields.isEmpty { try box.encode(changedFields, forKey: .changedFields) }
        try box.encode(before, forKey: .before)
        try box.encode(after, forKey: .after)
    }
}

/// Write Receipt for `cobble photos album <create|add|remove>`.
public struct PhotoAlbumWriteReceipt: Codable, Sendable, Equatable, Identifiable {
    public let action: String
    public let id: String
    public let title: String
    public let addedIds: [String]
    public let alreadyPresentIds: [String]
    public let removedIds: [String]
    public let notPresentIds: [String]
    public let dryRun: Bool

    public init(
        action: String,
        id: String,
        title: String,
        addedIds: [String] = [],
        alreadyPresentIds: [String] = [],
        removedIds: [String] = [],
        notPresentIds: [String] = [],
        dryRun: Bool = false
    ) {
        self.action = action
        self.id = id
        self.title = title
        self.addedIds = addedIds
        self.alreadyPresentIds = alreadyPresentIds
        self.removedIds = removedIds
        self.notPresentIds = notPresentIds
        self.dryRun = dryRun
    }

    private enum CodingKeys: String, CodingKey {
        case action, id, title, addedIds, alreadyPresentIds, removedIds, notPresentIds, dryRun
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            action: try box.decode(String.self, forKey: .action),
            id: try box.decode(String.self, forKey: .id),
            title: try box.decode(String.self, forKey: .title),
            addedIds: try box.decodeIfPresent([String].self, forKey: .addedIds) ?? [],
            alreadyPresentIds: try box.decodeIfPresent([String].self, forKey: .alreadyPresentIds) ?? [],
            removedIds: try box.decodeIfPresent([String].self, forKey: .removedIds) ?? [],
            notPresentIds: try box.decodeIfPresent([String].self, forKey: .notPresentIds) ?? [],
            dryRun: try box.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        )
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
        if dryRun { try box.encode(true, forKey: .dryRun) }
    }
}
