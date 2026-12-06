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

/// Envelope metadata emitted by `cobble photos` subcommands.
public struct PhotosMeta: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = [
        "isSystemLibrary", "isBurstPick", "exists", "degraded", "dryRun", "retrySafe",
        "flashFired", "downloadedFromCloud", "isShared"
    ]
    public static let preservedEmptyArrayKeys: Set<String> = ["results"]
    public let command: String
    public let version: String?
    public let commit: String?
    public let libraryPath: String?
    public let isSystemLibrary: Bool?
    public let total: Int?
    public let nextCursor: String?
    public let warnings: [String]
    public let dryRun: Bool
    public let totalReclaimableBytes: Int64?

    public init(
        command: String,
        version: String? = SmithCore.version,
        commit: String? = SmithCore.buildCommit,
        libraryPath: String? = nil,
        isSystemLibrary: Bool? = nil,
        total: Int? = nil,
        nextCursor: String? = nil,
        warnings: [String] = [],
        dryRun: Bool = false,
        totalReclaimableBytes: Int64? = nil
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.libraryPath = libraryPath
        self.isSystemLibrary = isSystemLibrary
        self.total = total
        self.nextCursor = nextCursor
        self.warnings = warnings
        self.dryRun = dryRun
        self.totalReclaimableBytes = totalReclaimableBytes
    }
}

/// Typed output returned by `PhotosService` operations.
public struct PhotosOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable, SmithRenderablePage {
    public let meta: PhotosMeta
    package var preservedFalseKeys: Set<String> {
        ["isSystemLibrary", "isBurstPick", "exists", "degraded", "dryRun", "retrySafe",
         "flashFired", "downloadedFromCloud", "isShared"]
    }

    public let results: [Item]
    public let exitCode: SmithExitCode

    public init(meta: PhotosMeta, results: [Item], exitCode: SmithExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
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
    public let isShared: Bool
    public let originalFileSize: Int64?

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
        self.isShared = scope.isShared
        self.originalFileSize = originalFileSize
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
        subtypes = try fields.decode([String].self, forKey: .subtypes)
        creationDate = try fields.decodeIfPresent(Date.self, forKey: .creationDate)
        width = try fields.decodeIfPresent(Int.self, forKey: .width)
        height = try fields.decodeIfPresent(Int.self, forKey: .height)
        duration = try fields.decodeIfPresent(Double.self, forKey: .duration)
        title = try fields.decodeIfPresent(String.self, forKey: .title)
        caption = try fields.decodeIfPresent(String.self, forKey: .caption)
        keywords = try fields.decode([String].self, forKey: .keywords)
        rating = try fields.decodeIfPresent(Int.self, forKey: .rating)
        isFavorite = try fields.decode(Bool.self, forKey: .isFavorite)
        isHidden = try fields.decode(Bool.self, forKey: .isHidden)
        isEdited = try fields.decode(Bool.self, forKey: .isEdited)
        isBurst = try fields.decode(Bool.self, forKey: .isBurst)
        burstCount = try fields.decodeIfPresent(Int.self, forKey: .burstCount)
        location = try fields.decodeIfPresent(PhotoCoordinate.self, forKey: .location)
        scope = try fields.decodeIfPresent(PhotoAssetScope.self, forKey: .scope) ?? .personal
        isShared = try fields.decodeIfPresent(Bool.self, forKey: .isShared) ?? scope.isShared
        originalFileSize = try fields.decodeIfPresent(Int64.self, forKey: .originalFileSize)
    }

    init(row: PhotoSQLRow) throws {
        guard let uuid = row.string("ZUUID"), let filename = row.string("ZFILENAME"),
              let scope = row.string("assetScope").flatMap(PhotoAssetScope.init(rawValue:)),
              let json = row.string("keywords"),
              let keywords = try? JSONDecoder().decode([String].self, from: Data(json.utf8)) else {
            throw PhotosSchemaResolver.unsupported("Could not decode Media Asset metadata.")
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
