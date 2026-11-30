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
    public let scope: PhotoAssetScope?
    public let shared: Bool?
    public let minBytes: Int64?
    public let maxBytes: Int64?
    public let sort: PhotoQuerySort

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
        all: Bool = false,
        scope: PhotoAssetScope? = nil,
        shared: Bool? = nil,
        minBytes: Int64? = nil,
        maxBytes: Int64? = nil,
        sort: PhotoQuerySort = .date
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
        self.scope = scope
        self.shared = shared
        self.minBytes = minBytes
        self.maxBytes = maxBytes
        self.sort = sort
    }
}

/// Domain facade coordinating read-only SQLite queries and System-Library PhotoKit operations.
public struct PhotosService: Sendable {
    public let discoveryConfig: PhotosDiscoveryConfig
    public let operatingSystemVersion: OperatingSystemVersion
    public let libraryEngine: any PhotosLibraryEngine

    public init(
        discoveryConfig: PhotosDiscoveryConfig = .liveDefault(),
        operatingSystemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
        libraryEngine: any PhotosLibraryEngine = LivePhotosLibraryEngine()
    ) {
        self.discoveryConfig = discoveryConfig
        self.operatingSystemVersion = operatingSystemVersion
        self.libraryEngine = libraryEngine
    }

    public func libraries(
        searchRoots: [String] = [], libraryPath: String? = nil
    ) throws -> PhotosOutput<PhotoLibraryInfo> {
        try requireSupportedOS()
        let library = libraryPath.map { PhotosLibraryIdentityBridge.canonical(URL(fileURLWithPath: $0)) }
        if let library, library.pathExtension.lowercased() != "photoslibrary" {
            throw GrannyError(code: "invalid_library_path", message: "Specify a .photoslibrary bundle.",
                              exitCode: .usageError)
        }
        let discovery = PhotosLibraryDiscovery(config: discoveryConfig)
        let found = try discovery.discover(searchRoots: searchRoots, library: library)
        let selected = found.first { $0.path == library?.path }
        let meta = PhotosMeta(command: "photos libraries", libraryPath: selected?.path,
                              isSystemLibrary: selected?.isSystemLibrary, total: found.count)
        return PhotosOutput(meta: meta, results: found)
    }

    public func albums(
        libraryPath: String? = nil,
        includeHidden: Bool = false
    ) throws -> PhotosOutput<PhotoAlbumInfo> {
        try read(libraryPath: libraryPath, command: "photos albums") { catalog, _ in
            try catalog.albums(includeHidden: includeHidden, includeParticipants: true)
        } finish: { albums, _ in
            PhotoPage(items: albums.map { $0.decoded() }, total: albums.count)
        }
    }

    func requireSupportedOS() throws {
        guard operatingSystemVersion.majorVersion >= 26 else {
            throw GrannyError(code: "unsupported_macos_version", message: "Photos commands require macOS 26 or later.",
                              exitCode: .permissionOrGuardBlocked)
        }
    }

    func requirePhotoKitSystemLibrary(libraryPath: String?) throws -> URL {
        try requireSupportedOS()
        let status = libraryEngine.authorizationStatus()
        guard status == .granted else {
            throw GrannyError(
                code: "photos_permission_required",
                message: "Photos Read/Write access is required for exports and library changes.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "photos",
                status: status.rawValue,
                remediation: "Run granny authorize in an interactive terminal or enable Full Access in "
                    + "System Settings > Privacy & Security > Photos."
            )
        }
        guard let system = PhotosLibraryDiscovery(config: discoveryConfig).systemLibrary else {
            throw GrannyError(
                code: "library_identity_unverified",
                message: "The System Photo Library could not be identified.",
                exitCode: .permissionOrGuardBlocked
            )
        }
        let canonicalSystem = PhotosLibraryIdentityBridge.canonical(system)
        if let libraryPath {
            let requested = PhotosLibraryIdentityBridge.canonical(URL(fileURLWithPath: libraryPath))
            guard requested.path == canonicalSystem.path else {
                throw GrannyError(
                    code: "non_system_library_unsupported",
                    message: "PhotoKit exports and mutations operate exclusively on the System Photo Library.",
                    exitCode: .permissionOrGuardBlocked,
                    remediation: "Omit --library or designate the target library as the System Photo Library."
                )
            }
        }
        try libraryEngine.verifySystemLibraryBridge(
            systemLibraryURL: canonicalSystem,
            sampledSQLiteAssetIDs: try PhotosLibraryIdentityBridge.sampledAssetIDs(in: canonicalSystem)
        )
        return canonicalSystem
    }

    func read<T>(
        libraryPath: String?,
        command: String,
        _ body: (PhotosCatalog, URL) throws -> PhotoPage<T>
    ) throws -> PhotosOutput<T> {
        try read(libraryPath: libraryPath, command: command, snapshot: body) { page, _ in page }
    }

    func read<Snapshot, Item>(
        libraryPath: String?, command: String,
        snapshot: (PhotosCatalog, URL) throws -> Snapshot,
        finish: (Snapshot, URL) throws -> PhotoPage<Item>
    ) throws -> PhotosOutput<Item> {
        try requireSupportedOS()
        let system = PhotosLibraryDiscovery(config: discoveryConfig).systemLibrary
        guard let url = libraryPath.map({ URL(fileURLWithPath: $0) }) ?? system else {
            throw GrannyError(code: "not_found", message: "System Photo Library not found. Specify --library.",
                              exitCode: .notFound)
        }
        let library = PhotosLibraryIdentityBridge.canonical(url)
        let captured = try PhotosSQLiteStore.read(library: library) { store in
            try snapshot(PhotosCatalog(store: store), library)
        }
        let page = try finish(captured, library)
        return PhotosOutput(
            meta: PhotosMeta(
                command: command,
                libraryPath: library.path,
                isSystemLibrary: library.path == system?.path,
                total: page.total,
                nextCursor: page.nextCursor,
                warnings: page.warnings,
                totalReclaimableBytes: page.totalReclaimableBytes
            ),
            results: page.items
        )
    }
}

struct PhotoPage<Item> {
    let items: [Item]
    let total: Int
    var nextCursor: String?
    var warnings: [String] = []
    let totalReclaimableBytes: Int64?

    init(
        items: [Item], total: Int, nextCursor: String? = nil, warnings: [String] = [],
        totalReclaimableBytes: Int64? = nil
    ) {
        self.items = items
        self.total = total
        self.nextCursor = nextCursor
        self.warnings = warnings
        self.totalReclaimableBytes = totalReclaimableBytes
    }
}
