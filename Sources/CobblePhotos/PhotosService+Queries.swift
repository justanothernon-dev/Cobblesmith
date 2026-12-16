import Foundation
import SmithCore

extension PhotosService {
    public func people(
        includeHidden: Bool = false,
        kind: PhotoPeopleKind = .named,
        minFaces: Int? = nil,
        detectionKinds: [PhotoPersonDetectionKind] = [],
        limit: Int? = nil,
        samples: Int? = nil
    ) throws -> PhotosResult<PhotoPersonInfo> {
        try requireAtLeastOne([("--min-faces", minFaces), ("--limit", limit), ("--samples", samples)])
        return try read(command: "photos people") { catalog, _ in
            let people = catalog.schema.hasPeople
                ? try PhotosPeopleAndFacesDecoder(store: catalog.store).people(
                    includeHidden: includeHidden, kind: kind,
                    minFaces: minFaces, detectionKinds: detectionKinds, limit: limit, samples: samples
                ) : []
            return PhotoPage(items: people, total: people.count)
        }
    }

    public func list(_ request: PhotosQueryRequest = PhotosQueryRequest()) throws -> PhotosResult<PhotoAssetSummary> {
        let limit = request.limit ?? PhotosModelConstants.defaultPageLimit
        guard limit > 0 else { throw invalidQuery("A page limit must be positive.") }
        try request.validateSize()
        let cursor = try request.cursor.map { try PhotoPageCursor(token: $0, sort: request.sort) }
        let geo = try PhotosGeoFilter(near: request.near, radiusKm: request.radiusKm)
        return try read(command: "photos list") { catalog, _ in
            let snapshot = try catalog.captureQuery(request, geo: geo, cursor: cursor, limit: limit)
            let enrichment = request.includeSearchLabels
                ? try PhotoBatchEnrichment.capture(
                    catalog: catalog,
                    includeHidden: request.includeHidden,
                    assetKeys: snapshot.assetKeys
                )
                : nil
            return (snapshot, enrichment)
        } finish: { captured, library in
            var page = try captured.0.page(request: request, geo: geo, library: library)
            if let enrichment = captured.1 {
                page = enrichment.apply(to: page, library: library)
            }
            return page
        }
    }

    public func get(id: String) throws -> PhotosResult<PhotoAssetDetail> {
        try read(command: "photos get") { catalog, _ in
            try catalog.captureDetail(uuid: PhotosLibraryIdentityBridge.assetUUID(id))
        } finish: { captured, library in
            try captured.page(library: library)
        }
    }

    /// Targeted single-asset summary read for `cobble search` live hydration, skipping faces, EXIF,
    /// search-index labels, shared comments, and resource availability lookups.
    public func getSummary(id: String) throws -> PhotosResult<PhotoAssetSummary> {
        try read(command: "photos get") { catalog, _ in
            try catalog.captureSummary(uuid: PhotosLibraryIdentityBridge.assetUUID(id))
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
    case page(PhotoPage<PhotoAssetSummary>, assetKeys: [Int])
    case rich(PhotoQueryCandidates, PhotoPageCursor?, Int)

    var assetKeys: [Int]? {
        if case let .page(_, keys) = self { return keys }
        return nil
    }

    func page(
        request: PhotosQueryRequest, geo: PhotosGeoFilter?, library: URL
    ) throws -> PhotoPage<PhotoAssetSummary> {
        switch self {
        case .page(let page, _): return page
        case .rich(let candidates, let cursor, let limit):
            let (matching, warning) = candidates.matching(request: request, geo: geo, library: library)
            let remaining = matching.filter { entry in cursor.map { entry.cursor.isAfter($0) } ?? true }
            let page = remaining.prefix(limit)
            let next = page.count < remaining.count ? try page.last?.cursor.token() : nil
            return PhotoPage(items: page.map(\.asset), total: matching.count,
                             nextCursor: next, warnings: warning.map { [$0] } ?? [])
        }
    }
}

private extension PhotosCatalog {
    func captureSummary(uuid: String) throws -> PhotoPage<PhotoAssetSummary> {
        let sql = """
            \(assetProjection(includeKeywords: false))
            \(assetJoins) WHERE a.ZUUID = ? COLLATE NOCASE AND a.ZTRASHEDSTATE = 0
            """
        let assets = try store.rows(sql, [uuid], map: PhotoAssetSummary.init)
        guard let asset = assets.first else {
            throw SmithError(
                code: "not_found",
                message: "Media Asset not found in this Photo Library.",
                exitCode: .notFound
            )
        }
        return PhotoPage(items: [asset], total: nil)
    }

    func captureDetail(uuid: String) throws -> PhotoDetailSnapshot {
        let sql = """
            \(assetProjection(includeKeywords: true)), \(schema.placeProjection) AS placeArchive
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
            let comments = try PhotosSharedAlbumReader(store: store, schema: schema).comments(assetKey: key)
            return try PhotoDetailSnapshot(
                row: row, albumPaths: albums.map(\.album.path), burstMembers: members,
                modelVersion: schema.modelVersion, persons: persons,
                sharedComments: comments,
                availabilities: inventory.availabilities(assetKey: key),
                exif: inventory.exif(assetKey: key)
            )
        }
        guard let asset = assets.first else {
            throw SmithError(code: "not_found", message: "Media Asset not found in this Photo Library.",
                              exitCode: .notFound)
        }
        return asset
    }
}

private struct PhotoDetailSnapshot {
    let row: PhotoSQLRow
    let albumPaths: [String]
    let burstMembers: [String]
    let modelVersion: Int
    let persons: [PhotoDetectedPerson]
    let sharedComments: PhotoSharedCommentsSnapshot?
    let availabilities: PhotoResourceAvailabilities
    let exif: PhotoEXIFInfo?

    func page(library: URL) throws -> PhotoPage<PhotoAssetDetail> {
        let asset = try PhotoAssetSummary(row: row)
        let (labels, warnings) = loadSearchLabels(assetID: asset.id, library: library)
        let detail = PhotoAssetDetail(
            id: asset.id, originalFilename: asset.originalFilename, mediaKind: asset.mediaKind,
            uti: asset.uti, subtypes: asset.subtypes, creationDate: asset.creationDate,
            modificationDate: row.date("ZMODIFICATIONDATE"), addedDate: row.date("ZADDEDDATE"),
            timezoneName: nonEmpty(row.string("ZTIMEZONENAME")), dimensions: dimensionsString(),
            orientation: row.integer("ZORIENTATION").flatMap { $0 != 1 ? $0 : nil },
            durationSeconds: asset.durationSeconds, sizeBytes: asset.sizeBytes,
            title: asset.title, caption: asset.caption, keywords: asset.keywords, rating: asset.rating,
            isFavorite: asset.isFavorite, isHidden: asset.isHidden, isEdited: asset.isEdited,
            location: asset.location, place: PhotosReversePlaceUnarchiver.decode(row.blob("placeArchive")),
            albums: albumPaths, persons: persons, searchLabels: labels,
            sharedComments: sharedComments?.decoded() ?? [],
            originalAvailability: availabilities.original, editedAvailability: availabilities.edited,
            pairedVideoAvailability: availabilities.pairedVideo, exif: exif,
            burstId: row.string("ZAVALANCHEUUID"),
            isBurstPick: asset.isBurst && row.integer("isPick") == 1, burstMemberIds: burstMembers
        )
        return PhotoPage(items: [detail], total: nil, warnings: warnings)
    }

    private func loadSearchLabels(assetID: String, library: URL) -> (PhotoSearchLabels?, [String]) {
        do {
            let labels = try PhotosSearchIndexReader(library: library, modelVersion: modelVersion)
                .labels(for: [assetID])[assetID]
                ?? PhotoSearchLabels(labels: [], richLabels: [], landmarks: [], detectedText: [], documentTypes: [])
            return (labels, [])
        } catch {
            return (nil, [searchIndexWarning(error)])
        }
    }

    private func dimensionsString() -> String? {
        guard let width = row.integer("ZWIDTH"), let height = row.integer("ZHEIGHT"), width > 0, height > 0 else {
            return nil
        }
        return "\(width)x\(height)"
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
            let candidates = try captureCandidates(
                filter, text: text, matchPlace: matchPlace, sort: request.sort,
                includeKeywords: request.includeSearchLabels
            )
            return .rich(candidates, cursor, limit)
        }
        let countSQL = "SELECT count(*) AS total \(assetJoins) WHERE \(filter.sql)"
        let total = try store.rows(countSQL, filter.arguments) { $0.integer("total") ?? 0 }[0]
        if let cursor { filter.continueAfter(cursor) }
        let pageLimit = limit == Int.max ? "" : "LIMIT \(limit + 1)"
        let sql = """
            \(assetProjection(includeKeywords: request.includeSearchLabels)) \(assetJoins) WHERE \(filter.sql)
            ORDER BY \(request.sort.orderBy) \(pageLimit)
            """
        let entries = try store.rows(sql, filter.arguments) { row in
            try (PhotoAssetSummary(row: row), PhotoPageCursor(row: row, sort: request.sort), row.integer("Z_PK"))
        }
        let more = entries.count > limit
        let page = more ? entries.dropLast() : entries[...]
        return .page(
            PhotoPage(items: page.map(\.0), total: total, nextCursor: try more ? page.last?.1.token() : nil),
            assetKeys: page.compactMap(\.2)
        )
    }

    private func captureCandidates(
        _ filter: PhotoFilter, text: PhotoFilter?, matchPlace: Bool, sort: PhotoQuerySort, includeKeywords: Bool
    ) throws -> PhotoQueryCandidates {
        let archive = matchPlace ? schema.placeProjection : "NULL"
        let sql = """
            \(assetProjection(includeKeywords: includeKeywords)),
            \(archive) AS placeArchive, \(text?.sql ?? "1") AS matchesText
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
        filter.addScope(request.scope, schema: schema)
        filter.addSize(minBytes: request.minBytes, maxBytes: request.maxBytes)
        return filter
    }

    private func addAlbum(_ value: String, to filter: inout PhotoFilter) throws {
        let albums = try albums(includeHidden: true).map(\.album)
        let matches = albums.filter { album in
            [album.id, album.path, album.title].contains { $0.caseInsensitiveCompare(value) == .orderedSame }
        }
        guard matches.count <= 1 else {
            throw SmithError(code: "ambiguous_album", message: "Several Albums match. Specify an Album UUID or path.",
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

private extension PhotosQueryRequest {
    func validateSize() throws {
        guard (minBytes ?? 0) >= 0, (maxBytes ?? 0) >= 0 else {
            throw invalidQuery("File size bounds must be nonnegative.")
        }
        if let minBytes, let maxBytes, minBytes > maxBytes {
            throw invalidQuery("The minimum file size must be at most the maximum file size.")
        }
    }
}
