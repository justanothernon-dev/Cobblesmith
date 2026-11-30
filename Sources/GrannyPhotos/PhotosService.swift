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

    public func libraries(searchRoots: [String] = []) throws -> PhotosOutput<PhotoLibraryInfo> {
        try requireSupportedOS()
        let found = try PhotosLibraryDiscovery(config: discoveryConfig).discover(searchRoots: searchRoots)
        return PhotosOutput(meta: PhotosMeta(command: "photos libraries", total: found.count), results: found)
    }

    public func query(_ request: PhotosQueryRequest = PhotosQueryRequest()) throws -> PhotosOutput<PhotoAssetSummary> {
        try read(libraryPath: request.libraryPath, command: "photos query") { catalog, library in
            try catalog.page(request, library: library)
        }
    }

    public func get(id: String, libraryPath: String? = nil) throws -> PhotosOutput<PhotoAssetDetail> {
        try read(libraryPath: libraryPath, command: "photos get") { catalog, library in
            try catalog.detailPage(uuid: PhotosLibraryIdentityBridge.assetUUID(id), library: library)
        }
    }

    public func albums(
        libraryPath: String? = nil,
        includeHidden: Bool = false
    ) throws -> PhotosOutput<PhotoAlbumInfo> {
        try read(libraryPath: libraryPath, command: "photos albums") { catalog, _ in
            let albums = try catalog.albums(includeHidden: includeHidden)
            return PhotoPage(items: albums, total: albums.count)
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
                code: "not_found",
                message: "System Photo Library could not be resolved.",
                exitCode: .notFound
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
        var sampledIDs: [String] = []
        let sqlitePath = canonicalSystem.appendingPathComponent("database/Photos.sqlite").path
        if FileManager.default.isReadableFile(atPath: sqlitePath) {
            sampledIDs = (try? PhotosSQLiteStore.read(library: canonicalSystem) { store in
                try store.rows(
                    "SELECT ZUUID FROM ZASSET WHERE ZTRASHEDSTATE = 0 AND ZUUID IS NOT NULL "
                    + "ORDER BY ZDATECREATED DESC LIMIT 5"
                ) { $0.string("ZUUID").map(PhotosLibraryIdentityBridge.assetUUID) }.compactMap { $0 }
            }) ?? []
        }
        try libraryEngine.verifySystemLibraryBridge(
            systemLibraryURL: canonicalSystem,
            sampledSQLiteAssetIDs: sampledIDs
        )
        return canonicalSystem
    }

    func read<T>(
        libraryPath: String?,
        command: String,
        _ body: (PhotosCatalog, URL) throws -> PhotoPage<T>
    ) throws -> PhotosOutput<T> {
        try requireSupportedOS()
        let system = PhotosLibraryDiscovery(config: discoveryConfig).systemLibrary
        guard let url = libraryPath.map({ URL(fileURLWithPath: $0) }) ?? system else {
            throw GrannyError(code: "not_found", message: "System Photo Library not found. Specify --library.",
                              exitCode: .notFound)
        }
        let library = PhotosLibraryIdentityBridge.canonical(url)
        let page = try PhotosSQLiteStore.read(library: library) { store in
            try body(PhotosCatalog(store: store), library)
        }
        return PhotosOutput(
            meta: PhotosMeta(
                command: command,
                libraryPath: library.path,
                isSystemLibrary: library.path == system?.path,
                total: page.total,
                nextCursor: page.nextCursor,
                warnings: page.warnings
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

    init(items: [Item], total: Int, nextCursor: String? = nil, warnings: [String] = []) {
        self.items = items
        self.total = total
        self.nextCursor = nextCursor
        self.warnings = warnings
    }
}

private extension PhotosCatalog {
    func detailPage(uuid: String, library: URL) throws -> PhotoPage<PhotoAssetDetail> {
        _ = library
        let asset = try detail(uuid: uuid)
        return PhotoPage(items: [asset], total: 1)
    }

    func page(_ request: PhotosQueryRequest, library: URL) throws -> PhotoPage<PhotoAssetSummary> {
        _ = library
        let limit = request.limit ?? 25
        guard limit > 0 else { throw invalidQuery("A page limit must be positive.") }
        let cursor = try request.cursor.map(PhotoPageCursor.init(token:))
        var filter = try filter(for: request)
        let countSQL = "SELECT count(*) AS total \(assetJoins) WHERE \(filter.sql)"
        let total = try store.rows(countSQL, filter.arguments) { $0.integer("total") ?? 0 }[0]
        if let cursor { filter.continueAfter(cursor) }
        let pageLimit = request.all || limit == Int.max ? "" : "LIMIT \(limit + 1)"
        let sql = """
            \(assetProjection) \(assetJoins) WHERE \(filter.sql)
            ORDER BY \(PhotosModelConstants.sort) \(pageLimit)
            """
        let entries = try store.rows(sql, filter.arguments) { row in
            try (PhotoAssetSummary(row: row), PhotoPageCursor(row: row))
        }
        let more = !request.all && entries.count > limit
        let page = more ? entries.dropLast() : entries[...]
        return PhotoPage(items: page.map(\.0), total: total, nextCursor: try more ? page.last?.1.token() : nil)
    }

    private func filter(for request: PhotosQueryRequest) throws -> PhotoFilter {
        var filter = PhotoFilter()
        guard request.person == nil, request.label == nil, request.place == nil,
              request.near == nil, request.radiusKm == nil else {
            throw invalidQuery("This Photos query filter is unavailable.")
        }
        if !request.includeHidden { filter.add("a.ZHIDDEN = 0") }
        if !request.includeBurstMembers {
            // Rank only visible burst members. All real picks survive, or the first frame if there are none.
            let visible = request.includeHidden ? "" : "AND a.ZHIDDEN = 0"
            filter.add("""
                (a.ZAVALANCHEUUID IS NULL OR a.Z_PK IN (
                  SELECT Z_PK FROM (
                    SELECT Z_PK, \(PhotosModelConstants.burstPick) AS pick,
                      max(\(PhotosModelConstants.burstPick)) OVER (PARTITION BY ZAVALANCHEUUID) AS hasPick,
                      row_number() OVER (PARTITION BY ZAVALANCHEUUID ORDER BY \(PhotosModelConstants.sort)) AS frame
                    FROM ZASSET a WHERE ZTRASHEDSTATE = 0 AND ZAVALANCHEUUID IS NOT NULL \(visible)
                  ) WHERE pick OR (coalesce(hasPick, 0) = 0 AND frame = 1)
                ))
                """)
        }
        if let favorite = request.favorite { filter.add("a.ZFAVORITE = \(favorite ? 1 : 0)") }
        if let edited = request.edited { filter.add("(coalesce(a.ZADJUSTMENTSSTATE, 0) != 0) = \(edited ? 1 : 0)") }
        if let burst = request.burst { filter.add("a.ZAVALANCHEUUID IS \(burst ? "NOT NULL" : "NULL")") }
        if let keyword = request.keyword {
            filter.add("EXISTS (SELECT 1 \(keywords) AND k.ZTITLE = ? COLLATE NOCASE)", [keyword])
        }
        if let text = request.text {
            let fields = ["a.ZFILENAME", "x.ZORIGINALFILENAME", "x.ZTITLE", "d.ZLONGDESCRIPTION"]
            let tests = fields.map { "instr(lower(\($0)), lower(?)) > 0" }
                + ["EXISTS (SELECT 1 \(keywords) AND instr(lower(k.ZTITLE), lower(?)) > 0)"]
            filter.add("(" + tests.joined(separator: " OR ") + ")", Array(repeating: text, count: tests.count))
        }
        if let album = request.album { try addAlbum(album, to: &filter) }
        try filter.addMediaAndDates(request, uti: schema.utiProjection)
        return filter
    }

    private func addAlbum(_ value: String, to filter: inout PhotoFilter) throws {
        let albums = try albums(includeHidden: true)
        let matches = albums.filter { album in
            [album.id, album.path, album.title].contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
        guard matches.count <= 1 else {
            throw GrannyError(code: "ambiguous_album", message: "Several Albums match. Specify an Album UUID or path.",
                              exitCode: .ambiguousTarget)
        }
        guard let id = matches.first?.id else { filter.add("0"); return }
        filter.add("""
            a.Z_PK IN (SELECT j.Z_3ASSETS FROM \(schema.albumTable) j
                       JOIN ZGENERICALBUM g ON g.Z_PK = j.\(schema.albumColumn) WHERE g.ZUUID = ? COLLATE NOCASE)
            """, [id])
    }
}

private func invalidQuery(_ message: String) -> GrannyError {
    GrannyError(code: "invalid_query", message: message, exitCode: .usageError)
}

private struct PhotoFilter {
    var sql = "a.ZTRASHEDSTATE = 0"
    var arguments: [String] = []

    mutating func add(_ predicate: String, _ values: [String] = []) {
        sql += " AND " + predicate
        arguments += values
    }

    mutating func continueAfter(_ cursor: PhotoPageCursor) {
        if let date = cursor.date {
            add("(a.ZDATECREATED < ? OR (a.ZDATECREATED = ? AND a.ZUUID > ?) OR a.ZDATECREATED IS NULL)",
                [String(date), String(date), cursor.uuid])
        } else {
            add("(a.ZDATECREATED IS NULL AND a.ZUUID > ?)", [cursor.uuid])
        }
    }

    mutating func addMediaAndDates(_ request: PhotosQueryRequest, uti: String) throws {
        for (value, comparison) in [(request.from, ">="), (request.end, "<")] {
            guard let value else { continue }
            guard let date = try? Date(value, strategy: .iso8601) else {
                throw invalidQuery("Use an ISO 8601 timestamp with a time zone.")
            }
            add("a.ZDATECREATED \(comparison) ?", [String(date.timeIntervalSinceReferenceDate)])
        }
        if !request.media.isEmpty {
            let predicates = request.media.map { type in
                switch type {
                case .image: return "a.ZKIND = 0"
                case .video: return "a.ZKIND = 1"
                case .selfie: return "x.ZCAMERACAPTUREDEVICE = 1"
                case .spatial: return "a.ZSPATIALTYPE > 0"
                case .raw: return "(\(uti) LIKE '%raw-image%' OR \(uti) IN (\(CompactUTITable.rawCodesSQL)))"
                default:
                    let code = PhotosModelConstants.mediaSubtypes.first { $0.value == type }?.key
                    return "a.ZKINDSUBTYPE = \(code ?? -1)"
                }
            }
            add("(" + predicates.joined(separator: " OR ") + ")")
        }
    }
}
