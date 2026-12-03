import Foundation
import SmithCore

/// Normalized top-left rectangle (`[0, 1]`) and optional pixel coordinates in displayed orientation.
public struct PhotoBoundingBox: Codable, Sendable, Equatable {
    public let originX: Double
    public let originY: Double
    public let width: Double
    public let height: Double
    public let pixelX: Int?
    public let pixelY: Int?
    public let pixelWidth: Int?
    public let pixelHeight: Int?

    public init(
        originX: Double,
        originY: Double,
        width: Double,
        height: Double,
        pixelX: Int? = nil,
        pixelY: Int? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil
    ) {
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
        self.pixelX = pixelX
        self.pixelY = pixelY
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// Recognized subject classification from `ZPERSON` / `ZDETECTEDFACE`.
public enum PhotoPersonDetectionKind: String, Codable, Sendable, Equatable, CaseIterable {
    case human
    case dog
    case cat
    case pet
    case unknown
}

/// Exported padded face crop written by `cobble photos people --export-crops`.
public struct PhotoExportedFaceCrop: Codable, Sendable, Equatable {
    public let assetId: String
    public let cropPath: String
    public let contextPath: String?
    public let faceBox: PhotoBoundingBox?
    public let captureDate: Date?
    public let degraded: Bool
    public let downloadedFromCloud: Bool

    public init(
        assetId: String,
        cropPath: String,
        contextPath: String? = nil,
        faceBox: PhotoBoundingBox? = nil,
        captureDate: Date? = nil,
        degraded: Bool = false,
        downloadedFromCloud: Bool = false
    ) {
        self.assetId = assetId
        self.cropPath = cropPath
        self.contextPath = contextPath
        self.faceBox = faceBox
        self.captureDate = captureDate
        self.degraded = degraded
        self.downloadedFromCloud = downloadedFromCloud
    }
}

/// Named Person or unnamed Face Cluster returned by `cobble photos people`.
public struct PhotoPersonInfo: Codable, Sendable, Equatable, Identifiable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = [
        "isSystemLibrary", "isFavorite", "isNamed", "degraded", "downloadedFromCloud"
    ]
    public static let preservedEmptyArrayKeys: Set<String> = ["results", "sampleAssetIds", "exportedCrops"]
    public let id: String
    public let displayName: String
    public let fullName: String?
    public let detectionKind: PhotoPersonDetectionKind
    public let isFavorite: Bool
    public let favoriteOrder: Int?
    public let assetCount: Int
    public let isNamed: Bool
    public let verifiedType: String?
    public let sampleAssetIds: [String]?
    public let exportedCrops: [PhotoExportedFaceCrop]?
    public let skippedDuplicates: Int?

    public init(
        id: String,
        displayName: String,
        fullName: String? = nil,
        detectionKind: PhotoPersonDetectionKind = .human,
        isFavorite: Bool = false,
        favoriteOrder: Int? = nil,
        assetCount: Int,
        isNamed: Bool = true,
        verifiedType: String? = nil,
        sampleAssetIds: [String]? = nil,
        exportedCrops: [PhotoExportedFaceCrop]? = nil,
        skippedDuplicates: Int? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.fullName = fullName
        self.detectionKind = detectionKind
        self.isFavorite = isFavorite
        self.favoriteOrder = favoriteOrder
        self.assetCount = assetCount
        self.isNamed = isNamed
        self.verifiedType = verifiedType
        self.sampleAssetIds = sampleAssetIds
        self.exportedCrops = exportedCrops
        self.skippedDuplicates = skippedDuplicates
    }

    func withCrops(_ crops: [PhotoExportedFaceCrop], skippedDuplicates: Int) -> Self {
        Self(
            id: id, displayName: displayName, fullName: fullName, detectionKind: detectionKind,
            isFavorite: isFavorite, favoriteOrder: favoriteOrder, assetCount: assetCount, isNamed: isNamed,
            verifiedType: verifiedType, sampleAssetIds: crops.map(\.assetId),
            exportedCrops: crops, skippedDuplicates: skippedDuplicates
        )
    }
}

/// Face or pet body detection on a Media Asset in `cobble photos get <id>`.
public struct PhotoDetectedPerson: Codable, Sendable, Equatable {
    public let personId: String?
    public let displayName: String?
    public let detectionKind: PhotoPersonDetectionKind
    public let faceBox: PhotoBoundingBox?
    public let bodyBox: PhotoBoundingBox?
    public let clusterId: String?

    public init(
        personId: String? = nil,
        displayName: String? = nil,
        detectionKind: PhotoPersonDetectionKind = .human,
        faceBox: PhotoBoundingBox? = nil,
        bodyBox: PhotoBoundingBox? = nil,
        clusterId: String? = nil
    ) {
        self.personId = personId
        self.displayName = displayName
        self.detectionKind = detectionKind
        self.faceBox = faceBox
        self.bodyBox = bodyBox
        self.clusterId = clusterId
    }
}

/// Locally decoded reverse-geocoded place hierarchy from `ZREVERSELOCATIONDATA`.
public struct PhotoPlaceInfo: Codable, Sendable, Equatable {
    public let name: String?
    public let addressString: String?
    public let subLocality: String?
    public let locality: String?
    public let subAdministrativeArea: String?
    public let administrativeArea: String?
    public let postalCode: String?
    public let country: String?
    public let isoCountryCode: String?
    public let isHome: Bool

    public init(
        name: String? = nil,
        addressString: String? = nil,
        subLocality: String? = nil,
        locality: String? = nil,
        subAdministrativeArea: String? = nil,
        administrativeArea: String? = nil,
        postalCode: String? = nil,
        country: String? = nil,
        isoCountryCode: String? = nil,
        isHome: Bool = false
    ) {
        self.name = name
        self.addressString = addressString
        self.subLocality = subLocality
        self.locality = locality
        self.subAdministrativeArea = subAdministrativeArea
        self.administrativeArea = administrativeArea
        self.postalCode = postalCode
        self.country = country
        self.isoCountryCode = isoCountryCode
        self.isHome = isHome
    }
}

/// Search-index scene and landmark labels read from `psi.sqlite` (macOS 26) or `leo.sqlite` (macOS 27).
public struct PhotoSearchLabels: Codable, Sendable, Equatable {
    public let labels: [String]
    public let richLabels: [String]
    public let landmarks: [String]

    public init(labels: [String] = [], richLabels: [String] = [], landmarks: [String] = []) {
        self.labels = labels
        self.richLabels = richLabels
        self.landmarks = landmarks
    }
}

/// Participant in an iCloud Shared Album (`ZSHARE` / `ZSHAREPARTICIPANT`).
public struct PhotoShareParticipant: Codable, Sendable, Equatable {
    public let name: String?
    public let email: String?
    public let phone: String?
    public let role: String
    public let isCurrentUser: Bool

    public init(
        name: String? = nil,
        email: String? = nil,
        phone: String? = nil,
        role: String,
        isCurrentUser: Bool = false
    ) {
        self.name = name
        self.email = email
        self.phone = phone
        self.role = role
        self.isCurrentUser = isCurrentUser
    }
}

/// Like or comment entry on an iCloud Shared Album Media Asset (`ZCLOUDSHAREDCOMMENT`).
public struct PhotoSharedComment: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let isLike: Bool
    public let text: String?
    public let author: String?
    public let isMine: Bool
    public let createdAt: Date?

    public init(
        id: String,
        isLike: Bool,
        text: String? = nil,
        author: String? = nil,
        isMine: Bool = false,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.isLike = isLike
        self.text = text
        self.author = author
        self.isMine = isMine
        self.createdAt = createdAt
    }
}

/// Local vs. cloud availability of an underlying Media Asset resource.
public enum PhotoResourceAvailability: String, Codable, Sendable, Equatable {
    case local
    case remote
    case unavailable
}

/// Single underlying file/stream belonging to a Media Asset (`ZINTERNALRESOURCE` / bundle inspection).
public struct PhotoResourceItem: Codable, Sendable, Equatable {
    public let role: String
    public let uti: String?
    public let byteSize: Int64?
    public let availability: PhotoResourceAvailability
    public let localPath: String?

    public init(
        role: String,
        uti: String? = nil,
        byteSize: Int64? = nil,
        availability: PhotoResourceAvailability,
        localPath: String? = nil
    ) {
        self.role = role
        self.uti = uti
        self.byteSize = byteSize
        self.availability = availability
        self.localPath = localPath
    }
}

/// Full Media Asset record returned by `cobble photos get <id>`.
public struct PhotoAssetDetail: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let filename: String
    public let originalFilename: String?
    public let mediaKind: String
    public let uti: String?
    public let subtypes: [String]
    public let creationDate: Date?
    public let modificationDate: Date?
    public let addedDate: Date?
    public let timezoneName: String?
    public let timezoneOffsetSeconds: Int?
    public let width: Int?
    public let height: Int?
    public let orientation: Int?
    public let duration: Double?
    public let title: String?
    public let caption: String?
    public let keywords: [String]
    public let rating: Int?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let isEdited: Bool
    public let location: PhotoCoordinate?
    public let place: PhotoPlaceInfo?
    public let albums: [String]
    public let persons: [PhotoDetectedPerson]
    public let searchLabels: PhotoSearchLabels?
    public let sharedComments: [PhotoSharedComment]
    public let resources: [PhotoResourceItem]
    public let exif: PhotoEXIFInfo?
    public let burstId: String?
    public let isBurstPick: Bool
    public let burstMemberIds: [String]

    public init(
        id: String,
        filename: String,
        originalFilename: String? = nil,
        mediaKind: String,
        uti: String? = nil,
        subtypes: [String] = [],
        creationDate: Date? = nil,
        modificationDate: Date? = nil,
        addedDate: Date? = nil,
        timezoneName: String? = nil,
        timezoneOffsetSeconds: Int? = nil,
        width: Int? = nil,
        height: Int? = nil,
        orientation: Int? = nil,
        duration: Double? = nil,
        title: String? = nil,
        caption: String? = nil,
        keywords: [String] = [],
        rating: Int? = nil,
        isFavorite: Bool = false,
        isHidden: Bool = false,
        isEdited: Bool = false,
        location: PhotoCoordinate? = nil,
        place: PhotoPlaceInfo? = nil,
        albums: [String] = [],
        persons: [PhotoDetectedPerson] = [],
        searchLabels: PhotoSearchLabels? = nil,
        sharedComments: [PhotoSharedComment] = [],
        resources: [PhotoResourceItem] = [],
        exif: PhotoEXIFInfo? = nil,
        burstId: String? = nil,
        isBurstPick: Bool = false,
        burstMemberIds: [String] = []
    ) {
        self.id = id
        self.filename = filename
        self.originalFilename = originalFilename
        self.mediaKind = mediaKind
        self.uti = uti
        self.subtypes = subtypes
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.addedDate = addedDate
        self.timezoneName = timezoneName
        self.timezoneOffsetSeconds = timezoneOffsetSeconds
        self.width = width
        self.height = height
        self.orientation = orientation
        self.duration = duration
        self.title = title
        self.caption = caption
        self.keywords = keywords
        self.rating = rating
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.isEdited = isEdited
        self.location = location
        self.place = place
        self.albums = albums
        self.persons = persons
        self.searchLabels = searchLabels
        self.sharedComments = sharedComments
        self.resources = resources
        self.exif = exif
        self.burstId = burstId
        self.isBurstPick = isBurstPick
        self.burstMemberIds = burstMemberIds
    }
}
