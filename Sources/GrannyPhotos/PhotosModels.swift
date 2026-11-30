import Foundation
import GrannyCore

/// Discovered Photo Library bundle reported by `granny photos libraries`.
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

/// Envelope metadata emitted by `granny photos` subcommands.
public struct PhotosMeta: Codable, Sendable, Equatable {
    public let command: String
    public let version: String?
    public let commit: String?
    public let libraryPath: String?
    public let isSystemLibrary: Bool?
    public let total: Int?
    public let nextCursor: String?
    public let warnings: [String]
    public let dryRun: Bool

    public init(
        command: String,
        version: String? = GrannyCore.version,
        commit: String? = GrannyCore.buildCommit,
        libraryPath: String? = nil,
        isSystemLibrary: Bool? = nil,
        total: Int? = nil,
        nextCursor: String? = nil,
        warnings: [String] = [],
        dryRun: Bool = false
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
    }
}

/// Typed output returned by `PhotosService` operations.
public struct PhotosOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable {
    public let meta: PhotosMeta
    public let results: [Item]
    public let exitCode: GrannyExitCode

    public init(meta: PhotosMeta, results: [Item], exitCode: GrannyExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }
}

/// Media type and subtype filters accepted by `granny photos query --media`.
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

/// Classification of an Album in a Photo Library.
public enum PhotoAlbumKind: String, Codable, Sendable, Equatable {
    case user
    case shared
}

/// Summary of a user Album or iCloud Shared Album returned by `granny photos albums`.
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

/// Compact Media Asset summary returned by `granny photos query`.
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
        location: PhotoCoordinate? = nil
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
    }
}
