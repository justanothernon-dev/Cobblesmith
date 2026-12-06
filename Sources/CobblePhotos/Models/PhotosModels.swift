import Foundation
import SmithCore

/// Discovered Photo Library bundle reported by `cobble photos libraries`.
public struct PhotoLibraryInfo: Codable, Sendable, Equatable {
    public let path: String
    public let name: String
    public let isSystemLibrary: Bool
    public let exists: Bool
    public let modelVersion: Int?
    public let sources: [String]

    public init(
        path: String,
        name: String,
        isSystemLibrary: Bool,
        exists: Bool = true,
        modelVersion: Int? = nil,
        sources: [String] = []
    ) {
        self.path = path
        self.name = name
        self.isSystemLibrary = isSystemLibrary
        self.exists = exists
        self.modelVersion = modelVersion
        self.sources = sources
    }
}

/// A rendered-ready Photos page: shared run outcome plus `PhotosOutcomeExtras`.
public typealias PhotosResult<Item: Encodable & Sendable> = SmithPage<PhotosOutcomeExtras, Item>

/// Photos-specific line-1 outcome keys merged beside `SmithOutcome`.
public struct PhotosOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    /// Set only when a read targets an explicit non-system `--library`; `nil` for the System Photo Library.
    public let libraryPath: String?
    /// Set on `photos duplicates`.
    public let totalReclaimableBytes: Int64?

    public init(libraryPath: String? = nil, totalReclaimableBytes: Int64? = nil) {
        self.libraryPath = libraryPath
        self.totalReclaimableBytes = totalReclaimableBytes
    }
}

/// Media type and subtype filters accepted by `cobble photos query --media`.
public enum PhotoMediaFilter: String, Codable, Sendable, Equatable, CaseIterable {
    case image
    case video
    case live
    case raw
    case screenshot
    case selfie
    case panorama
    case slomo
    case timelapse
    case screenRecording = "screen-recording"
    case spatial
}

/// Geographic coordinate on a Media Asset.
public struct PhotoCoordinate: Codable, Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

extension PhotoCoordinate {
    static func parse(_ text: String) -> Self? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let lat = Double(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return validated(latitude: lat, longitude: lon)
    }

    static func validated(latitude: Double, longitude: Double) -> Self? {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return Self(latitude: latitude, longitude: longitude)
    }
}

/// Classification of an Album in a Photo Library.
public enum PhotoAlbumKind: String, Codable, Sendable, Equatable {
    case user
    case shared
}

/// Summary of a user Album or iCloud Shared Album returned by `cobble photos albums`.
public struct PhotoAlbumInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let kind: PhotoAlbumKind
    public let folderPath: String?
    public let path: String
    public let assetCount: Int
    public let startDate: Date?
    public let endDate: Date?
    public let owner: String?
    public let participants: [PhotoShareParticipant]
    public let commentCount: Int?
    public let likeCount: Int?
    /// Detail level used when encoding; `summary` omits `folderPath` and `participants`.
    public var view: OutputView = .summary

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, folderPath, path, assetCount, startDate, endDate, owner, participants
        case commentCount, likeCount
    }

    public init(
        id: String,
        title: String,
        kind: PhotoAlbumKind = .user,
        folderPath: String? = nil,
        path: String? = nil,
        assetCount: Int,
        startDate: Date? = nil,
        endDate: Date? = nil,
        owner: String? = nil,
        participants: [PhotoShareParticipant] = [],
        commentCount: Int? = nil,
        likeCount: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.folderPath = folderPath
        if let path {
            self.path = path
        } else if let folderPath, !folderPath.isEmpty {
            self.path = "\(folderPath)/\(title)"
        } else {
            self.path = title
        }
        self.assetCount = assetCount
        self.startDate = startDate
        self.endDate = endDate
        self.owner = owner
        self.participants = participants
        self.commentCount = commentCount
        self.likeCount = likeCount
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        title = try fields.decode(String.self, forKey: .title)
        kind = try fields.decode(PhotoAlbumKind.self, forKey: .kind)
        folderPath = try fields.decodeIfPresent(String.self, forKey: .folderPath)
        path = try fields.decode(String.self, forKey: .path)
        assetCount = try fields.decode(Int.self, forKey: .assetCount)
        startDate = try fields.decodeIfPresent(Date.self, forKey: .startDate)
        endDate = try fields.decodeIfPresent(Date.self, forKey: .endDate)
        owner = try fields.decodeIfPresent(String.self, forKey: .owner)
        participants = try fields.decodeIfPresent([PhotoShareParticipant].self, forKey: .participants) ?? []
        commentCount = try fields.decodeIfPresent(Int.self, forKey: .commentCount)
        likeCount = try fields.decodeIfPresent(Int.self, forKey: .likeCount)
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(title, forKey: .title)
        try fields.encode(kind, forKey: .kind)
        try fields.encode(path, forKey: .path)
        try fields.encode(assetCount, forKey: .assetCount)
        try fields.encodeIfPresent(startDate, forKey: .startDate)
        try fields.encodeIfPresent(endDate, forKey: .endDate)
        try fields.encodeIfPresent(owner, forKey: .owner)
        try fields.encodeIfPresent(commentCount, forKey: .commentCount)
        try fields.encodeIfPresent(likeCount, forKey: .likeCount)
        guard view == .full else { return }
        try fields.encodeIfPresent(folderPath, forKey: .folderPath)
        if !participants.isEmpty { try fields.encode(participants, forKey: .participants) }
    }

    public func with(view: OutputView) -> Self {
        var copy = self
        copy.view = view
        return copy
    }
}

/// Where a Media Asset came from in the Photo Library.
public enum PhotoAssetScope: String, Codable, Sendable, Equatable {
    case personal
    case sharedAlbum = "shared_album"
    case syndicated

    var isShared: Bool { self != .personal }
}

/// Ordering of Media Assets returned by `cobble photos query`.
public enum PhotoQuerySort: String, Codable, Sendable, Equatable {
    case date
    case size
}

/// Compact Media Asset summary returned by `cobble photos query`.
public struct PhotoAssetSummary: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let filename: String
    public let originalFilename: String?
    public let mediaKind: String
    public let uti: String?
    public let subtypes: [String]
    public let creationDate: Date?
    public let width: Int?
    public let height: Int?
    public let duration: Double?
    public let title: String?
    public let caption: String?
    public let keywords: [String]
    public let rating: Int?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let isEdited: Bool
    public let isBurst: Bool
    public let burstCount: Int?
    public let location: PhotoCoordinate?
    public let scope: PhotoAssetScope
    public let originalFileSize: Int64?
    /// Detail level used when encoding; `summary` omits `uti`, `keywords`, `rating`, `isHidden`,
    /// `burstCount` and `location`.
    public var view: OutputView = .summary

    enum CodingKeys: String, CodingKey {
        case id, filename, originalFilename, mediaKind, uti, subtypes, creationDate, width, height, duration
        case title, caption, keywords, rating, isFavorite, isHidden, isEdited, isBurst, burstCount, location
        case scope, originalFileSize
    }

    public init(
        id: String,
        filename: String,
        originalFilename: String? = nil,
        mediaKind: String,
        uti: String? = nil,
        subtypes: [String] = [],
        creationDate: Date? = nil,
        width: Int? = nil,
        height: Int? = nil,
        duration: Double? = nil,
        title: String? = nil,
        caption: String? = nil,
        keywords: [String] = [],
        rating: Int? = nil,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        isEdited: Bool = false,
        isBurst: Bool = false,
        burstCount: Int? = nil,
        location: PhotoCoordinate? = nil,
        scope: PhotoAssetScope = .personal,
        originalFileSize: Int64? = nil
    ) {
        self.id = id
        self.filename = filename
        self.originalFilename = originalFilename
        self.mediaKind = mediaKind
        self.uti = uti
        self.subtypes = subtypes
        self.creationDate = creationDate
        self.width = width
        self.height = height
        self.duration = duration
        self.title = title
        self.caption = caption
        self.keywords = keywords
        self.rating = rating
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.isEdited = isEdited
        self.isBurst = isBurst
        self.burstCount = burstCount
        self.location = location
        self.scope = scope
        self.originalFileSize = originalFileSize
    }

    public func with(view: OutputView) -> Self {
        var copy = self
        copy.view = view
        return copy
    }
}
extension PhotoAssetSummary {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        filename = try fields.decode(String.self, forKey: .filename)
        originalFilename = try fields.decodeIfPresent(String.self, forKey: .originalFilename)
        mediaKind = try fields.decode(String.self, forKey: .mediaKind)
        uti = try fields.decodeIfPresent(String.self, forKey: .uti)
        subtypes = try fields.decodeIfPresent([String].self, forKey: .subtypes) ?? []
        creationDate = try fields.decodeIfPresent(Date.self, forKey: .creationDate)
        width = try fields.decodeIfPresent(Int.self, forKey: .width)
        height = try fields.decodeIfPresent(Int.self, forKey: .height)
        duration = try fields.decodeIfPresent(Double.self, forKey: .duration)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        caption = try fields.decodeIfPresent(String.self, forKey: .caption)
        keywords = try fields.decodeIfPresent([String].self, forKey: .keywords) ?? []
        rating = try fields.decodeIfPresent(Int.self, forKey: .rating)
        isFavorite = try fields.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isHidden = try fields.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        isEdited = try fields.decodeIfPresent(Bool.self, forKey: .isEdited) ?? false
        isBurst = try fields.decodeIfPresent(Bool.self, forKey: .isBurst) ?? false
        burstCount = try fields.decodeIfPresent(Int.self, forKey: .burstCount)
        location = try fields.decodeIfPresent(PhotoCoordinate.self, forKey: .location)
        scope = try fields.decodeIfPresent(PhotoAssetScope.self, forKey: .scope) ?? .personal
        originalFileSize = try fields.decodeIfPresent(Int64.self, forKey: .originalFileSize)
        view = uti != nil || location != nil || !keywords.isEmpty ? .full : .summary
    }

    public func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(filename, forKey: .filename)
        if let originalFilename, !originalFilename.isEmpty, originalFilename != filename {
            try fields.encode(originalFilename, forKey: .originalFilename)
        }
        try fields.encode(mediaKind, forKey: .mediaKind)
        if !subtypes.isEmpty { try fields.encode(subtypes, forKey: .subtypes) }
        try fields.encodeIfPresent(creationDate, forKey: .creationDate)
        try fields.encodeIfPresent(width, forKey: .width)
        try fields.encodeIfPresent(height, forKey: .height)
        if let duration, duration > 0 { try fields.encode(duration, forKey: .duration) }
        try fields.encodeIfPresent(nonEmpty(title), forKey: .title)
        try fields.encodeIfPresent(nonEmpty(caption), forKey: .caption)
        if isFavorite { try fields.encode(true, forKey: .isFavorite) }
        if isEdited { try fields.encode(true, forKey: .isEdited) }
        if isBurst { try fields.encode(true, forKey: .isBurst) }
        if scope != .personal { try fields.encode(scope, forKey: .scope) }
        try fields.encodeIfPresent(originalFileSize, forKey: .originalFileSize)
        guard view == .full else { return }
        try fields.encodeIfPresent(nonEmpty(uti), forKey: .uti)
        if !keywords.isEmpty { try fields.encode(keywords, forKey: .keywords) }
        try fields.encodeIfPresent(rating, forKey: .rating)
        if isHidden { try fields.encode(true, forKey: .isHidden) }
        try fields.encodeIfPresent(burstCount, forKey: .burstCount)
        try fields.encodeIfPresent(location, forKey: .location)
    }

    init(row: PhotoSQLRow) throws {
        guard let uuid = row.string("ZUUID"), let filename = row.string("ZFILENAME"),
              let scope = row.string("assetScope").flatMap(PhotoAssetScope.init(rawValue:)) else {
            throw PhotosSchemaResolver.unsupported("Could not decode Media Asset metadata.")
        }
        let keywords: [String]
        if let json = row.string("keywords") {
            guard let decoded = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else {
                throw PhotosSchemaResolver.unsupported("Could not decode Media Asset metadata.")
            }
            keywords = decoded
        } else {
            keywords = []
        }
        let mediaKind = switch row.integer("ZKIND") {
        case 0: "image"
        case 1: "video"
        default: "unknown"
        }
        let uti = CompactUTITable.identifier(row.string("uti"))
        self.init(
            id: uuid.uppercased(), filename: filename, originalFilename: row.string("ZORIGINALFILENAME"),
            mediaKind: mediaKind, uti: uti, subtypes: PhotosModelConstants.subtypes(row, uti: uti),
            creationDate: row.date("ZDATECREATED"), width: row.integer("ZWIDTH"), height: row.integer("ZHEIGHT"),
            duration: row.number("ZDURATION"), title: row.string("ZTITLE"), caption: row.string("ZLONGDESCRIPTION"),
            keywords: keywords, rating: row.integer("rating"), isFavorite: row.integer("ZFAVORITE") == 1,
            isHidden: (row.integer("ZHIDDEN") ?? 0) != 0, isEdited: (row.integer("ZADJUSTMENTSSTATE") ?? 0) != 0,
            isBurst: row.string("ZAVALANCHEUUID") != nil, burstCount: row.integer("burstCount"),
            location: PhotosModelConstants.coordinate(row), scope: scope,
            originalFileSize: row.integer64("ZORIGINALFILESIZE")
        )
    }
}

extension PhotoAssetDetail {
    init(row: PhotoSQLRow, albumPaths: [String], burstMembers: [String]) throws {
        let asset = try PhotoAssetSummary(row: row)
        self.init(
            id: asset.id, filename: asset.filename, originalFilename: asset.originalFilename,
            mediaKind: asset.mediaKind, uti: asset.uti, subtypes: asset.subtypes, creationDate: asset.creationDate,
            modificationDate: row.date("ZMODIFICATIONDATE"), addedDate: row.date("ZADDEDDATE"),
            timezoneName: row.string("ZTIMEZONENAME"), timezoneOffsetSeconds: row.integer("ZTIMEZONEOFFSET"),
            width: asset.width, height: asset.height, orientation: row.integer("ZORIENTATION"),
            duration: asset.duration, title: asset.title, caption: asset.caption, keywords: asset.keywords,
            rating: asset.rating,
            isFavorite: asset.isFavorite, isHidden: asset.isHidden, isEdited: asset.isEdited, location: asset.location,
            albums: albumPaths, burstId: row.string("ZAVALANCHEUUID"),
            isBurstPick: asset.isBurst && row.integer("isPick") == 1, burstMemberIds: burstMembers
        )
    }
}
