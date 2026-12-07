import Foundation
import SmithCore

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

/// Batch metadata snapshot (`Albums`, named `Persons`, reverse-geocoded places, and `psi`/`leo` search labels
/// including Live Text OCR) attached when `PhotosQueryRequest.includeSearchLabels` is requested.
struct PhotoBatchEnrichment {
    let modelVersion: Int
    let albumsByAsset: [String: [String]]
    let personsByAsset: [String: [String]]
    let placesByAsset: [String: PhotoPlaceInfo]

    static func capture(catalog: PhotosCatalog, includeHidden: Bool) throws -> Self {
        let albumsByAsset = try captureAlbums(catalog: catalog, includeHidden: includeHidden)
        let personsByAsset = try captureNamedPersons(catalog: catalog)
        let placesByAsset = try capturePlaces(catalog: catalog)
        return Self(
            modelVersion: catalog.schema.modelVersion,
            albumsByAsset: albumsByAsset,
            personsByAsset: personsByAsset,
            placesByAsset: placesByAsset
        )
    }

    func apply(to page: PhotoPage<PhotoAssetSummary>, library: URL) -> PhotoPage<PhotoAssetSummary> {
        guard !page.items.isEmpty else { return page }
        var warnings = page.warnings
        let labelsByID: [String: PhotoSearchLabels]
        do {
            labelsByID = try PhotosSearchIndexReader(library: library, modelVersion: modelVersion)
                .labels(for: page.items.map(\.id))
        } catch {
            labelsByID = [:]
            let msg = (error as? SmithError)?.code == "photos_search_index_missing"
                ? "Photo Library search index is missing."
                : "Photo Library search index could not be read."
            if !warnings.contains(msg) { warnings.append(msg) }
        }
        let enriched = page.items.map { item -> PhotoAssetSummary in
            var copy = item
            copy.albums = albumsByAsset[item.id] ?? []
            copy.persons = personsByAsset[item.id] ?? []
            copy.place = placesByAsset[item.id]
            if let labels = labelsByID[item.id], !labels.isEmpty { copy.searchLabels = labels }
            return copy
        }
        return PhotoPage(items: enriched, total: page.total, nextCursor: page.nextCursor, warnings: warnings)
    }

    private static func captureAlbums(catalog: PhotosCatalog, includeHidden: Bool) throws -> [String: [String]] {
        let allAlbums = try catalog.albums(includeHidden: includeHidden).map(\.album)
        let pathByUUID = Dictionary(uniqueKeysWithValues: allAlbums.map { ($0.id.uppercased(), $0.path) })
        var map: [String: [String]] = [:]
        try catalog.store.forEachRow("""
            SELECT upper(a.ZUUID) AS assetUUID, upper(g.ZUUID) AS albumUUID
            FROM \(catalog.schema.albumTable) j
            JOIN ZASSET a ON a.Z_PK = j.Z_3ASSETS
            JOIN ZGENERICALBUM g ON g.Z_PK = j.\(catalog.schema.albumColumn)
            WHERE a.ZTRASHEDSTATE = 0 AND g.ZTRASHEDSTATE = 0 AND g.ZKIND = 2
            """, []) { row in
                guard let assetID = row.string("assetUUID"),
                      let albumID = row.string("albumUUID"),
                      let path = pathByUUID[albumID] else { return }
                map[assetID, default: []].append(path)
            }
        if let shareEntity = catalog.schema.collectionShareEntity {
            try catalog.store.forEachRow("""
                SELECT upper(a.ZUUID) AS assetUUID, upper(s.ZUUID) AS albumUUID
                FROM ZASSET a JOIN ZSHARE s ON s.Z_PK = a.ZCOLLECTIONSHARE
                WHERE a.ZTRASHEDSTATE = 0 AND s.ZTRASHEDSTATE = 0 AND s.Z_ENT = ?
                """, [String(shareEntity)]) { row in
                    guard let assetID = row.string("assetUUID"),
                          let albumID = row.string("albumUUID"),
                          let path = pathByUUID[albumID] else { return }
                    map[assetID, default: []].append(path)
                }
        }
        return map.mapValues { Array(Set($0)).sorted() }
    }

    private static func captureNamedPersons(catalog: PhotosCatalog) throws -> [String: [String]] {
        guard catalog.schema.hasPeople else { return [:] }
        var map: [String: [String]] = [:]
        try catalog.store.forEachRow("""
            SELECT upper(a.ZUUID) AS assetUUID, \(PhotosPeopleAndFacesDecoder.displayName) AS personName
            \(PhotosPeopleAndFacesDecoder.membershipJoin)
            JOIN ZASSET a ON a.Z_PK = f.ZASSETFORFACE
            WHERE a.ZTRASHEDSTATE = 0 AND \(PhotosPeopleAndFacesDecoder.visibleNamedFace)
            """, []) { row in
                guard let assetID = row.string("assetUUID"),
                      let name = row.string("personName"), !name.isEmpty else { return }
                map[assetID, default: []].append(name)
            }
        return map.mapValues { Array(Set($0)).sorted() }
    }

    private static func capturePlaces(catalog: PhotosCatalog) throws -> [String: PhotoPlaceInfo] {
        guard catalog.schema.placeProjection != "NULL" else { return [:] }
        var map: [String: PhotoPlaceInfo] = [:]
        let sql = """
            SELECT upper(a.ZUUID) AS assetUUID, \(catalog.schema.placeProjection) AS placeArchive
            \(catalog.assetJoins) WHERE a.ZTRASHEDSTATE = 0 AND \(catalog.schema.placeProjection) IS NOT NULL
            """
        try catalog.store.forEachRow(sql, []) { row in
            guard let assetID = row.string("assetUUID"),
                  let place = PhotosReversePlaceUnarchiver.decode(row.blob("placeArchive")) else { return }
            map[assetID] = place
        }
        return map
    }
}
