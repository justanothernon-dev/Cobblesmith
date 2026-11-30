import Foundation
import GrannyCore

/// Injectable filesystem and Spotlight inputs for Photo Library discovery.
public struct PhotosDiscoveryConfig: Sendable, Equatable {
    public let homeDirectory: URL
    public let photolibrarydGroupPlistURL: URL
    public let photolibrarydContainerPlistURL: URL
    public let photosAppPlistURL: URL
    public let spotlightLibraryPaths: [String]?

    public init(
        homeDirectory: URL,
        photolibrarydGroupPlistURL: URL? = nil,
        photolibrarydContainerPlistURL: URL? = nil,
        photosAppPlistURL: URL? = nil,
        spotlightLibraryPaths: [String]? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.photolibrarydGroupPlistURL = photolibrarydGroupPlistURL ?? homeDirectory.appendingPathComponent(
            "Library/Group Containers/group.com.apple.photolibraryd.private/Library/Preferences/"
            + "group.com.apple.photolibraryd.private.plist"
        )
        self.photolibrarydContainerPlistURL = photolibrarydContainerPlistURL ?? homeDirectory.appendingPathComponent(
            "Library/Containers/com.apple.photolibraryd/Data/Library/Preferences/com.apple.photolibraryd.plist"
        )
        self.photosAppPlistURL = photosAppPlistURL ?? homeDirectory.appendingPathComponent(
            "Library/Containers/com.apple.Photos/Data/Library/Preferences/com.apple.Photos.plist"
        )
        self.spotlightLibraryPaths = spotlightLibraryPaths
    }

    public static func liveDefault() -> Self {
        Self(homeDirectory: GrannyPaths.homeDirectoryURL())
    }
}

/// Filter and pagination options for `granny photos query`.
public struct PhotosQueryRequest: Sendable, Equatable {
    public let libraryPath: String?
    public let from: String?
    public let end: String?
    public let text: String?
    public let album: String?
    public let person: String?
    public let keyword: String?
    public let label: String?
    public let place: String?
    public let media: [PhotoMediaFilter]
    public let favorite: Bool?
    public let edited: Bool?
    public let burst: Bool?
    public let near: String?
    public let radiusKm: Double?
    public let includeHidden: Bool
    public let includeBurstMembers: Bool
    public let limit: Int?
    public let cursor: String?
    public let all: Bool

    public init(
        libraryPath: String? = nil,
        from: String? = nil,
        end: String? = nil,
        text: String? = nil,
        album: String? = nil,
        person: String? = nil,
        keyword: String? = nil,
        label: String? = nil,
        place: String? = nil,
        media: [PhotoMediaFilter] = [],
        favorite: Bool? = nil,
        edited: Bool? = nil,
        burst: Bool? = nil,
        near: String? = nil,
        radiusKm: Double? = nil,
        includeHidden: Bool = false,
        includeBurstMembers: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil,
        all: Bool = false
    ) {
        self.libraryPath = libraryPath
        self.from = from
        self.end = end
        self.text = text
        self.album = album
        self.person = person
        self.keyword = keyword
        self.label = label
        self.place = place
        self.media = media
        self.favorite = favorite
        self.edited = edited
        self.burst = burst
        self.near = near
        self.radiusKm = radiusKm
        self.includeHidden = includeHidden
        self.includeBurstMembers = includeBurstMembers
        self.limit = limit
        self.cursor = cursor
        self.all = all
    }
}

/// Domain facade coordinating read-only SQLite queries and System-Library PhotoKit operations.
public struct PhotosService: Sendable {
    public let discoveryConfig: PhotosDiscoveryConfig
    public let operatingSystemVersion: OperatingSystemVersion

    public init(
        discoveryConfig: PhotosDiscoveryConfig = .liveDefault(),
        operatingSystemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) {
        self.discoveryConfig = discoveryConfig
        self.operatingSystemVersion = operatingSystemVersion
    }

    public func libraries(searchRoots: [String] = []) throws -> PhotosOutput<PhotoLibraryInfo> {
        _ = searchRoots
        throw GrannyError(code: "not_implemented", message: "Photos libraries discovery not yet implemented.")
    }

    public func query(_ request: PhotosQueryRequest = PhotosQueryRequest()) throws -> PhotosOutput<PhotoAssetSummary> {
        _ = request
        throw GrannyError(code: "not_implemented", message: "Photos query not yet implemented.")
    }

    public func get(id: String, libraryPath: String? = nil) throws -> PhotosOutput<PhotoAssetDetail> {
        _ = (id, libraryPath)
        throw GrannyError(code: "not_implemented", message: "Photos get not yet implemented.")
    }

    public func albums(
        libraryPath: String? = nil,
        includeHidden: Bool = false
    ) throws -> PhotosOutput<PhotoAlbumInfo> {
        _ = (libraryPath, includeHidden)
        throw GrannyError(code: "not_implemented", message: "Photos albums not yet implemented.")
    }
}
