import Foundation
import GrannyCore

extension PhotosService {
    public func people(
        libraryPath: String? = nil,
        includeHidden: Bool = false,
        includeUnnamed: Bool = false,
        minFaces: Int? = nil,
        detectionKinds: [PhotoPersonDetectionKind] = [],
        limit: Int? = nil,
        samples: Int? = nil
    ) throws -> PhotosOutput<PhotoPersonInfo> {
        for (flag, value) in [("--min-faces", minFaces), ("--limit", limit), ("--samples", samples)] {
            if let value, value < 1 { throw invalidQuery("\(flag) must be at least 1.") }
        }
        return try read(libraryPath: libraryPath, command: "photos people") { catalog, _ in
            let people = catalog.schema.hasPeople
                ? try PhotosPeopleAndFacesDecoder(store: catalog.store).people(
                    includeHidden: includeHidden, includeUnnamed: includeUnnamed, minFaces: minFaces,
                    detectionKinds: detectionKinds, limit: limit, samples: samples
                ) : []
            return PhotoPage(items: people, total: people.count)
        }
    }

    public func query(_ request: PhotosQueryRequest = PhotosQueryRequest()) throws -> PhotosOutput<PhotoAssetSummary> {
        let limit = request.limit ?? 25
        guard limit > 0 else { throw invalidQuery("A page limit must be positive.") }
        try request.validateScopeAndSize()
        let cursor = try request.cursor.map { try PhotoPageCursor(token: $0, sort: request.sort) }
        let geo = try PhotosGeoFilter(near: request.near, radiusKm: request.radiusKm)
        return try read(libraryPath: request.libraryPath, command: "photos query") { catalog, _ in
            try catalog.captureQuery(request, geo: geo, cursor: cursor, limit: limit)
        } finish: { captured, library in
            try captured.page(request: request, geo: geo, library: library)
        }
    }

    public func get(id: String, libraryPath: String? = nil) throws -> PhotosOutput<PhotoAssetDetail> {
        try read(libraryPath: libraryPath, command: "photos get") { catalog, _ in
            try catalog.captureDetail(uuid: PhotosLibraryIdentityBridge.assetUUID(id))
        } finish: { captured, library in
            captured.page(library: library)
        }
    }
}

struct PhotoQueryCandidate {
    let asset: PhotoAssetSummary
    let cursor: PhotoPageCursor
    let placeArchive: Data?
    let matchesText: Bool

    func matchesPlace(_ request: PhotosQueryRequest) -> Bool {
        if matchesText, request.place == nil { return true }
        let place = PhotosReversePlaceUnarchiver.decode(placeArchive)
        if let text = request.text, !matchesText, !PhotosReversePlaceUnarchiver.matches(text, place: place) {
            return false
        }
        return request.place.map { PhotosReversePlaceUnarchiver.matches($0, place: place) } ?? true
    }
}

struct PhotoQueryCandidates {
    let entries: [PhotoQueryCandidate]
    let modelVersion: Int

    func matching(
        request: PhotosQueryRequest, geo: PhotosGeoFilter?, library: URL
    ) -> (entries: [PhotoQueryCandidate], warning: String?) {
        let nearby = entries.filter { geo?.contains($0.asset.location) ?? true }
        guard let label = request.label else {
            return (nearby.filter { $0.matchesPlace(request) }, nil)
        }
        do {
            let labels = try PhotosSearchIndexReader(library: library, modelVersion: modelVersion)
                .labels(for: nearby.map(\.asset.id))
            let matching = nearby.filter { entry in
                guard let indexed = labels[entry.asset.id] else { return false }
                return (indexed.labels + indexed.richLabels + indexed.landmarks)
                    .contains { $0.caseInsensitiveCompare(label) == .orderedSame } && entry.matchesPlace(request)
            }
            return (matching, nil)
        } catch {
            return ([], searchIndexWarning(error))
        }
    }
}

enum PhotoQuerySnapshot {
    case page(PhotoPage<PhotoAssetSummary>)
    case rich(PhotoQueryCandidates, PhotoPageCursor?, Int)

    func page(
        request: PhotosQueryRequest, geo: PhotosGeoFilter?, library: URL
    ) throws -> PhotoPage<PhotoAssetSummary> {
        switch self {
        case .page(let page): return page
        case .rich(let candidates, let cursor, let limit):
            let (matching, warning) = candidates.matching(request: request, geo: geo, library: library)
            let remaining = matching.filter { entry in cursor.map { entry.cursor.isAfter($0) } ?? true }
            let page = remaining.prefix(request.all ? remaining.count : limit)
            let next = page.count < remaining.count ? try page.last?.cursor.token() : nil
            return PhotoPage(items: page.map(\.asset), total: matching.count,
                             nextCursor: next, warnings: warning.map { [$0] } ?? [])
        }
    }
}

private func searchIndexWarning(_ error: Error) -> String {
    (error as? GrannyError)?.code == "photos_search_index_missing"
        ? "Photo Library search index is missing."
        : "Photo Library search index could not be read."
}

private extension PhotosCatalog {
    func captureDetail(uuid: String) throws -> PhotoDetailSnapshot {
        let sql = """
            \(assetProjection), \(schema.placeProjection) AS placeArchive
            \(assetJoins) WHERE a.ZUUID = ? COLLATE NOCASE AND a.ZTRASHEDSTATE = 0
            """
        let assets = try store.rows(sql, [uuid]) { row in
            guard let key = row.integer("Z_PK") else { throw PhotosSchemaResolver.unsupported("Missing asset key.") }
            let albums = try albums(includeHidden: true, containing: key)
            let members = try row.string("ZAVALANCHEUUID").map { burst in
                try store.rows("""
                    SELECT upper(ZUUID) AS uuid FROM ZASSET a WHERE ZAVALANCHEUUID = ? AND ZTRASHEDSTATE = 0
                    ORDER BY \(PhotosModelConstants.sort)
                    """, [burst]) { $0.string("uuid") }.compactMap { $0 }
            } ?? []
            let persons = schema.hasPeople
                ? try PhotosPeopleAndFacesDecoder(store: store).detections(assetKey: key, asset: row) : []
            let inventory = PhotosResourceInventory(store: store)
            return try PhotoDetailSnapshot(
                asset: PhotoAssetDetail(row: row, albumPaths: albums.map(\.album.path), burstMembers: members),
                placeArchive: row.blob("placeArchive"), modelVersion: schema.modelVersion, persons: persons,
                sharedComments: PhotosSharedAlbumReader(store: store, schema: schema).comments(assetKey: key),
                resources: inventory.resources(assetKey: key), exif: inventory.exif(assetKey: key)
            )
        }
        guard let asset = assets.first else {
            throw GrannyError(code: "not_found", message: "Media Asset not found in this Photo Library.",
                              exitCode: .notFound)
        }
        return asset
    }
}

private struct PhotoDetailSnapshot {
    let asset: PhotoAssetDetail
    let placeArchive: Data?
    let modelVersion: Int
    let persons: [PhotoDetectedPerson]
    let sharedComments: PhotoSharedCommentsSnapshot
    let resources: [PhotoResourceItem]
    let exif: PhotoEXIFInfo?

    func page(library: URL) -> PhotoPage<PhotoAssetDetail> {
        let labels: PhotoSearchLabels?
        var warnings: [String] = []
        do {
            labels = try PhotosSearchIndexReader(library: library, modelVersion: modelVersion)
                .labels(for: [asset.id])[asset.id] ?? PhotoSearchLabels()
        } catch {
            labels = nil
            warnings.append(searchIndexWarning(error))
        }
        let detail = PhotoAssetDetail(
            id: asset.id, filename: asset.filename, originalFilename: asset.originalFilename,
            mediaKind: asset.mediaKind, uti: asset.uti, subtypes: asset.subtypes, creationDate: asset.creationDate,
            modificationDate: asset.modificationDate, addedDate: asset.addedDate, timezoneName: asset.timezoneName,
            timezoneOffsetSeconds: asset.timezoneOffsetSeconds, width: asset.width, height: asset.height,
            orientation: asset.orientation, duration: asset.duration, title: asset.title, caption: asset.caption,
            keywords: asset.keywords, rating: asset.rating, isFavorite: asset.isFavorite, isHidden: asset.isHidden,
            isEdited: asset.isEdited, location: asset.location,
            place: PhotosReversePlaceUnarchiver.decode(placeArchive),
            albums: asset.albums, persons: persons, searchLabels: labels, sharedComments: sharedComments.decoded(),
            resources: resources, exif: exif, burstId: asset.burstId, isBurstPick: asset.isBurstPick,
            burstMemberIds: asset.burstMemberIds
        )
        return PhotoPage(items: [detail], total: 1, warnings: warnings)
    }
}

extension PhotosCatalog {
    func captureQuery(
        _ request: PhotosQueryRequest, geo: PhotosGeoFilter?, cursor: PhotoPageCursor?, limit: Int
    ) throws -> PhotoQuerySnapshot {
        let text = request.text.map(textPredicate)
        var filter = try filter(for: request, geo: geo)
        if let place = request.place, !place.isEmpty { filter.add("\(schema.placeProjection) IS NOT NULL") }
        let matchSavedText = text != nil && schema.placeProjection != "NULL"
        if let text {
            let predicate = matchSavedText ? "(\(text.sql) OR \(schema.placeProjection) IS NOT NULL)" : text.sql
            filter.add(predicate, text.arguments)
        }
        if matchSavedText || request.label != nil || request.place != nil || geo != nil {
            let matchPlace = matchSavedText || request.place != nil
            let candidates = try captureCandidates(filter, text: text, matchPlace: matchPlace, sort: request.sort)
            return .rich(candidates, cursor, limit)
        }
        let countSQL = "SELECT count(*) AS total \(assetJoins) WHERE \(filter.sql)"
        let total = try store.rows(countSQL, filter.arguments) { $0.integer("total") ?? 0 }[0]
        if let cursor { filter.continueAfter(cursor) }
        let pageLimit = request.all || limit == Int.max ? "" : "LIMIT \(limit + 1)"
        let sql = """
            \(assetProjection) \(assetJoins) WHERE \(filter.sql)
            ORDER BY \(request.sort.orderBy) \(pageLimit)
            """
        let entries = try store.rows(sql, filter.arguments) { row in
            try (PhotoAssetSummary(row: row), PhotoPageCursor(row: row, sort: request.sort))
        }
        let more = !request.all && entries.count > limit
        let page = more ? entries.dropLast() : entries[...]
        return .page(PhotoPage(items: page.map(\.0), total: total,
                               nextCursor: try more ? page.last?.1.token() : nil))
    }

    private func captureCandidates(
        _ filter: PhotoFilter, text: PhotoFilter?, matchPlace: Bool, sort: PhotoQuerySort
    ) throws -> PhotoQueryCandidates {
        let archive = matchPlace ? schema.placeProjection : "NULL"
        let sql = """
            \(assetProjection), \(archive) AS placeArchive, \(text?.sql ?? "1") AS matchesText
            \(assetJoins) WHERE \(filter.sql) ORDER BY \(sort.orderBy)
            """
        let entries = try store.rows(sql, (text?.arguments ?? []) + filter.arguments) { row in
            try PhotoQueryCandidate(
                asset: PhotoAssetSummary(row: row), cursor: PhotoPageCursor(row: row, sort: sort),
                placeArchive: row.blob("placeArchive"), matchesText: row.integer("matchesText") == 1
            )
        }
        return PhotoQueryCandidates(entries: entries, modelVersion: schema.modelVersion)
    }

    private func textPredicate(_ text: String) -> PhotoFilter {
        let fields = ["a.ZFILENAME", "x.ZORIGINALFILENAME", "x.ZTITLE", "d.ZLONGDESCRIPTION"]
        let tests = fields.map { "instr(lower(\($0)), lower(?)) > 0" }
            + ["EXISTS (SELECT 1 \(keywords) AND instr(lower(k.ZTITLE), lower(?)) > 0)"]
        return PhotoFilter(sql: "(" + tests.joined(separator: " OR ") + ")",
                           arguments: Array(repeating: text, count: tests.count))
    }

    private func filter(for request: PhotosQueryRequest, geo: PhotosGeoFilter?) throws -> PhotoFilter {
        var filter = PhotoFilter()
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
        if let album = request.album { try addAlbum(album, to: &filter) }
        if let person = request.person { addPerson(person, to: &filter) }
        if let geo {
            let bounds = geo.bounds
            filter.add(bounds.sql, bounds.values)
        }
        try filter.addMediaAndDates(request, schema: schema)
        filter.addScopeAndSize(request, schema: schema)
        return filter
    }

    private func addAlbum(_ value: String, to filter: inout PhotoFilter) throws {
        let albums = try albums(includeHidden: true).map(\.album)
        let matches = albums.filter { album in
            [album.id, album.path, album.title].contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
        guard matches.count <= 1 else {
            throw GrannyError(code: "ambiguous_album", message: "Several Albums match. Specify an Album UUID or path.",
                              exitCode: .ambiguousTarget)
        }
        guard let match = matches.first else { filter.add("0"); return }
        if match.kind == .shared, let entity = schema.collectionShareEntity {
            filter.add("""
                a.ZCOLLECTIONSHARE IN (SELECT Z_PK FROM ZSHARE WHERE Z_ENT = ?
                  AND ZTRASHEDSTATE = 0 AND ZUUID = ? COLLATE NOCASE)
                """, [String(entity), match.id])
            return
        }
        filter.add("""
            a.Z_PK IN (SELECT j.Z_3ASSETS FROM \(schema.albumTable) j
                       JOIN ZGENERICALBUM g ON g.Z_PK = j.\(schema.albumColumn) WHERE g.ZUUID = ? COLLATE NOCASE)
            """, [match.id])
    }

    private func addPerson(_ value: String, to filter: inout PhotoFilter) {
        guard schema.hasPeople else { filter.add("0"); return }
        if let uuid = UUID(uuidString: value) {
            filter.add("""
                EXISTS (SELECT 1 \(PhotosPeopleAndFacesDecoder.membershipJoin)
                  WHERE f.ZASSETFORFACE = a.Z_PK AND \(PhotosPeopleAndFacesDecoder.visibleFace)
                  AND p.ZPERSONUUID = ? COLLATE NOCASE)
                """, [uuid.uuidString])
            return
        }
        filter.add("""
            EXISTS (SELECT 1 \(PhotosPeopleAndFacesDecoder.membershipJoin)
              WHERE f.ZASSETFORFACE = a.Z_PK AND \(PhotosPeopleAndFacesDecoder.visibleNamedFace)
              AND (p.ZPERSONUUID = ? COLLATE NOCASE
                OR \(PhotosPeopleAndFacesDecoder.displayName) = ? COLLATE NOCASE))
            """, [value, value])
    }
}

private func invalidQuery(_ message: String) -> GrannyError {
    GrannyError(code: "invalid_query", message: message, exitCode: .usageError)
}

private extension PhotosQueryRequest {
    func validateScopeAndSize() throws {
        if let scope, let shared, scope.isShared != shared {
            throw invalidQuery("The selected scope conflicts with the shared filter.")
        }
        guard (minBytes ?? 0) >= 0, (maxBytes ?? 0) >= 0 else {
            throw invalidQuery("File size bounds must be nonnegative.")
        }
        if let minBytes, let maxBytes, minBytes > maxBytes {
            throw invalidQuery("The minimum file size must be at most the maximum file size.")
        }
    }
}

private struct PhotoFilter {
    var sql = "a.ZTRASHEDSTATE = 0"
    var arguments: [String] = []

    mutating func add(_ predicate: String, _ values: [String] = []) {
        sql += " AND " + predicate
        arguments += values
    }

    mutating func continueAfter(_ cursor: PhotoPageCursor) {
        let date = dateContinuation(cursor)
        guard cursor.sort == .size else { add(date.sql, date.arguments); return }
        let column = PhotosModelConstants.originalFileSize
        if let size = cursor.size {
            add("(\(column) < CAST(? AS INTEGER) OR \(column) IS NULL "
                + "OR (\(column) = CAST(? AS INTEGER) AND \(date.sql)))", [String(size), String(size)] + date.arguments)
        } else {
            add("(\(column) IS NULL AND \(date.sql))", date.arguments)
        }
    }

    private func dateContinuation(_ cursor: PhotoPageCursor) -> (sql: String, arguments: [String]) {
        if let date = cursor.date {
            return ("(a.ZDATECREATED < ? OR (a.ZDATECREATED = ? AND a.ZUUID > ?) OR a.ZDATECREATED IS NULL)",
                    [String(date), String(date), cursor.uuid])
        }
        return ("(a.ZDATECREATED IS NULL AND a.ZUUID > ?)", [cursor.uuid])
    }

    mutating func addScopeAndSize(_ request: PhotosQueryRequest, schema: PhotosSchemaResolver) {
        let scope = PhotosModelConstants.assetScope(schema.bundleScopeProjection)
        if let requestedScope = request.scope {
            add("\(scope) = ?", [requestedScope.rawValue])
        } else if let shared = request.shared {
            add("\(scope) \(shared ? "!=" : "=") ?", [PhotoAssetScope.personal.rawValue])
        }
        let size = PhotosModelConstants.originalFileSize
        if let minimum = request.minBytes { add("\(size) >= CAST(? AS INTEGER)", [String(minimum)]) }
        if let maximum = request.maxBytes { add("\(size) <= CAST(? AS INTEGER)", [String(maximum)]) }
    }

    mutating func addMediaAndDates(_ request: PhotosQueryRequest, schema: PhotosSchemaResolver) throws {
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
                case .raw:
                    let primary = CompactUTITable.rawPredicate(schema.utiProjection)
                    return "(\(primary) OR \(schema.rawAlternatePredicate))"
                default:
                    let code = PhotosModelConstants.mediaSubtypes.first { $0.value == type }?.key
                    return "a.ZKINDSUBTYPE = \(code ?? -1)"
                }
            }
            add("(" + predicates.joined(separator: " OR ") + ")")
        }
    }
}
