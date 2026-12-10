import Foundation
import SmithCore

func searchIndexWarning(_ error: Error) -> String {
    (error as? SmithError)?.code == "photos_search_index_missing"
        ? "Photo Library search index is missing."
        : "Photo Library search index could not be read."
}

/// Batch metadata snapshot (`Albums`, named `Persons`, reverse-geocoded places, and `psi`/`leo` search labels
/// including Live Text OCR) attached when `PhotosQueryRequest.includeSearchLabels` is requested.
struct PhotoBatchEnrichment {
    let modelVersion: Int
    let albumsByAsset: [String: [String]]
    let personsByAsset: [String: [String]]
    let placesByAsset: [String: PhotoPlaceInfo]

    static func capture(catalog: PhotosCatalog, includeHidden: Bool, assetKeys: [Int]? = nil) throws -> Self {
        let scopedKeys = assetKeys.flatMap { $0.count <= 2_500 ? $0 : nil }
        let albumsByAsset = try captureAlbums(catalog: catalog, includeHidden: includeHidden, assetKeys: scopedKeys)
        let personsByAsset = try captureNamedPersons(catalog: catalog, assetKeys: scopedKeys)
        let placesByAsset = try capturePlaces(catalog: catalog, assetKeys: scopedKeys)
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
            let msg = searchIndexWarning(error)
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

    private static func keyChunks(_ assetKeys: [Int]) -> [[Int]] {
        stride(from: 0, to: assetKeys.count, by: 500).map {
            Array(assetKeys[$0..<min($0 + 500, assetKeys.count)])
        }
    }

    private static func inList(_ keys: [Int]) -> String {
        keys.map(String.init).joined(separator: ",")
    }

    private static func captureAlbums(
        catalog: PhotosCatalog, includeHidden: Bool, assetKeys: [Int]?
    ) throws -> [String: [String]] {
        if let assetKeys, assetKeys.isEmpty { return [:] }
        let allAlbums = try catalog.albums(includeHidden: includeHidden).map(\.album)
        let pathByUUID = Dictionary(uniqueKeysWithValues: allAlbums.map { ($0.id.uppercased(), $0.path) })
        if let assetKeys {
            return try captureScopedAlbums(catalog: catalog, assetKeys: assetKeys, pathByUUID: pathByUUID)
        }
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

    private static func captureScopedAlbums(
        catalog: PhotosCatalog, assetKeys: [Int], pathByUUID: [String: String]
    ) throws -> [String: [String]] {
        var map: [String: [String]] = [:]
        for chunk in keyChunks(assetKeys) {
            let ids = inList(chunk)
            try catalog.store.forEachRow("""
                SELECT upper(a.ZUUID) AS assetUUID, upper(g.ZUUID) AS albumUUID
                FROM ZASSET a
                CROSS JOIN \(catalog.schema.albumTable) j ON j.Z_3ASSETS = a.Z_PK
                JOIN ZGENERICALBUM g ON g.Z_PK = j.\(catalog.schema.albumColumn)
                WHERE a.Z_PK IN (\(ids)) AND a.ZTRASHEDSTATE = 0 AND g.ZTRASHEDSTATE = 0 AND g.ZKIND = 2
                """, []) { row in
                    guard let assetID = row.string("assetUUID"),
                          let albumID = row.string("albumUUID"),
                          let path = pathByUUID[albumID] else { return }
                    map[assetID, default: []].append(path)
                }
            if let shareEntity = catalog.schema.collectionShareEntity {
                try catalog.store.forEachRow("""
                    SELECT upper(a.ZUUID) AS assetUUID, upper(s.ZUUID) AS albumUUID
                    FROM ZASSET a CROSS JOIN ZSHARE s ON s.Z_PK = a.ZCOLLECTIONSHARE
                    WHERE a.Z_PK IN (\(ids)) AND a.ZTRASHEDSTATE = 0 AND s.ZTRASHEDSTATE = 0 AND s.Z_ENT = ?
                    """, [String(shareEntity)]) { row in
                        guard let assetID = row.string("assetUUID"),
                              let albumID = row.string("albumUUID"),
                              let path = pathByUUID[albumID] else { return }
                        map[assetID, default: []].append(path)
                    }
            }
        }
        return map.mapValues { Array(Set($0)).sorted() }
    }

    private static func captureNamedPersons(
        catalog: PhotosCatalog, assetKeys: [Int]?
    ) throws -> [String: [String]] {
        guard catalog.schema.hasPeople else { return [:] }
        if let assetKeys, assetKeys.isEmpty { return [:] }
        var map: [String: [String]] = [:]
        if let assetKeys {
            for chunk in keyChunks(assetKeys) {
                let ids = inList(chunk)
                try catalog.store.forEachRow("""
                    SELECT upper(a.ZUUID) AS assetUUID, \(PhotosPeopleAndFacesDecoder.displayName) AS personName
                    FROM ZASSET a
                    CROSS JOIN ZDETECTEDFACE f ON f.ZASSETFORFACE = a.Z_PK
                    JOIN ZPERSON p ON p.Z_PK = f.ZPERSONFORFACE
                    WHERE a.Z_PK IN (\(ids)) AND a.ZTRASHEDSTATE = 0 AND \(PhotosPeopleAndFacesDecoder.visibleNamedFace)
                    """, []) { row in
                        guard let assetID = row.string("assetUUID"),
                              let name = row.string("personName"), !name.isEmpty else { return }
                        map[assetID, default: []].append(name)
                    }
            }
            return map.mapValues { Array(Set($0)).sorted() }
        }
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

    private static func capturePlaces(
        catalog: PhotosCatalog, assetKeys: [Int]?
    ) throws -> [String: PhotoPlaceInfo] {
        guard catalog.schema.placeProjection != "NULL" else { return [:] }
        if let assetKeys, assetKeys.isEmpty { return [:] }
        var map: [String: PhotoPlaceInfo] = [:]
        if let assetKeys {
            // CROSS JOIN keeps ZASSET primary-key lookup ahead of ZADDITIONALASSETATTRIBUTES (1.8 ms vs 331 ms).
            for chunk in keyChunks(assetKeys) {
                let ids = inList(chunk)
                let sql = """
                    SELECT upper(a.ZUUID) AS assetUUID, \(catalog.schema.placeProjection) AS placeArchive
                    FROM ZASSET a
                    CROSS JOIN ZADDITIONALASSETATTRIBUTES x ON x.Z_PK = a.ZADDITIONALATTRIBUTES
                    WHERE a.Z_PK IN (\(ids)) AND a.ZTRASHEDSTATE = 0 AND \(catalog.schema.placeProjection) IS NOT NULL
                    """
                try catalog.store.forEachRow(sql, []) { row in
                    guard let assetID = row.string("assetUUID"),
                          let place = PhotosReversePlaceUnarchiver.decode(row.blob("placeArchive")) else { return }
                    map[assetID] = place
                }
            }
            return map
        }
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
