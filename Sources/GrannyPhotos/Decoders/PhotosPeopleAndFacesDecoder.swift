// Copyright (c) 2019-2026 Rhet Turnbull
// Face relationships adapted from osxphotos (MIT).
import Foundation

struct PhotosPeopleAndFacesDecoder {
    let store: PhotosSQLiteStore

    static let personColumns: Set<String> = [
        "Z_PK", "ZPERSONUUID", "ZDISPLAYNAME", "ZFULLNAME", "ZTYPE", "ZMANUALORDER", "ZDETECTIONTYPE"
    ]
    static let faceColumns: Set<String> = [
        "Z_PK", "ZPERSONFORFACE", "ZASSETFORFACE", "ZISINTRASH", "ZHIDDEN", "ZDETECTIONTYPE",
        "ZCENTERX", "ZCENTERY", "ZSIZE"
    ]
    static let membershipJoin = "FROM ZDETECTEDFACE f JOIN ZPERSON p ON p.Z_PK = f.ZPERSONFORFACE"
    static let visibleFace = "coalesce(f.ZISINTRASH, 0) = 0 AND coalesce(f.ZHIDDEN, 0) = 0"
    private static let whitespace = "char(9, 10, 11, 12, 13, 32)"
    private static let fullName = "trim(p.ZFULLNAME, \(whitespace))"
    private static let named = "\(fullName) NOT IN ('', '_UNKNOWN_')"
    static let visibleNamedFace = "\(visibleFace) AND \(named)"
    private static let visibleUnnamedFace = "\(visibleFace) AND coalesce(\(named), 0) = 0"
    static let displayName = "coalesce(nullif(trim(p.ZDISPLAYNAME, \(whitespace)), ''), \(fullName))"

    func people(
        includeHidden: Bool,
        includeUnnamed: Bool,
        unnamedOnly: Bool = false,
        minFaces: Int?,
        detectionKinds: [PhotoPersonDetectionKind],
        limit: Int?,
        samples: Int? = nil
    ) throws -> [PhotoPersonInfo] {
        let visible = Self.visibleAssets(includeHidden: includeHidden)
        let verified = try store.columns(in: "ZPERSON").contains("ZVERIFIEDTYPE") ? "p.ZVERIFIEDTYPE" : "NULL"
        let kinds = Self.detectionKinds.filter { detectionKinds.contains($0.value) }.keys.sorted()
        let placeholders = kinds.map { _ in "?" }.joined(separator: ", ")
        let kindFilter = detectionKinds.isEmpty ? "" : "AND p.ZDETECTIONTYPE IN (\(placeholders))"
        let membership = unnamedOnly ? Self.visibleUnnamedFace
            : includeUnnamed ? Self.visibleFace : Self.visibleNamedFace
        let ordering = includeUnnamed || unnamedOnly
            ? "assetCount DESC, named DESC, coalesce(p.ZTYPE = 1, 0) DESC, upper(p.ZPERSONUUID)"
            : """
              (p.ZTYPE = 1) DESC, CASE WHEN p.ZTYPE = 1 THEN p.ZMANUALORDER END,
              displayName COLLATE NOCASE, p.ZPERSONUUID
              """
        let sampleSQL = try samples.map { _ in try sampleQuery(visible: visible) }
        return try store.rows("""
            SELECT p.Z_PK, p.ZPERSONUUID, p.ZFULLNAME, p.ZDETECTIONTYPE, p.ZTYPE, p.ZMANUALORDER,
                   \(Self.displayName) AS displayName, coalesce(\(Self.named), 0) AS named,
                   \(verified) AS verifiedType, count(DISTINCT a.Z_PK) AS assetCount
            \(Self.membershipJoin) JOIN ZASSET a ON a.Z_PK = f.ZASSETFORFACE
            WHERE \(membership) AND \(visible) AND length(trim(p.ZPERSONUUID)) > 0 \(kindFilter)
            GROUP BY p.Z_PK
            HAVING count(DISTINCT a.Z_PK) >= CAST(? AS INTEGER)
            ORDER BY \(ordering)
            LIMIT ?
            """, kinds.map(String.init) + [String(minFaces ?? 1), String(limit ?? -1)]) { row in
                let sampleIDs: [String]?
                if let sampleSQL, let samples, let key = row.integer("Z_PK") {
                    sampleIDs = try store.rows(sampleSQL, [String(key), String(samples)]) {
                        $0.string("ZUUID")?.uppercased() ?? ""
                    }
                } else {
                    sampleIDs = nil
                }
                return Self.person(row, sampleIDs: sampleIDs)
            }
    }

    private static func person(_ row: PhotoSQLRow, sampleIDs: [String]?) -> PhotoPersonInfo {
        let favorite = row.integer("ZTYPE") == 1
        let named = row.integer("named") == 1
        let verifiedType: String? = switch row.integer("verifiedType") {
        case 0: "unverified"
        case 1: "user_verified"
        case 2: "graph_verified"
        default: nil
        }
        return PhotoPersonInfo(
            id: row.string("ZPERSONUUID")?.uppercased() ?? "",
            displayName: named ? row.string("displayName") ?? "" : "",
            fullName: named ? row.string("ZFULLNAME") : nil,
            detectionKind: kind(row.integer("ZDETECTIONTYPE")),
            isFavorite: favorite, favoriteOrder: favorite ? row.integer("ZMANUALORDER") : nil,
            assetCount: row.integer("assetCount") ?? 0, isNamed: named,
            verifiedType: verifiedType, sampleAssetIds: sampleIDs
        )
    }

    private static func visibleAssets(includeHidden: Bool) -> String {
        includeHidden ? "a.ZTRASHEDSTATE = 0" : "a.ZTRASHEDSTATE = 0 AND a.ZHIDDEN = 0"
    }

    private func sampleQuery(visible: String) throws -> String {
        let ranking = try SampleRanking(store)
        // Always pick one face per asset, and one asset per non-null perceptual match group.
        return """
            WITH candidates AS (
                SELECT \(ranking.projection)
                FROM ZDETECTEDFACE f JOIN ZASSET a ON a.Z_PK = f.ZASSETFORFACE
                WHERE f.ZPERSONFORFACE = ? AND \(Self.visibleFace) AND \(visible)
                  AND length(trim(a.ZUUID)) > 0
            ), ranked AS (
                SELECT *, row_number() OVER (
                    PARTITION BY duplicateGroup, CASE WHEN duplicateGroup IS NULL THEN assetKey END
                    ORDER BY \(SampleRanking.order)
                ) AS sampleRank FROM candidates
            )
            SELECT assetUUID AS ZUUID FROM ranked WHERE sampleRank = 1 ORDER BY \(SampleRanking.order) LIMIT ?
            """
    }

    func cropClusters(_ request: PhotosPeopleCropExportRequest) throws -> [PhotosFaceCropExporter.Cluster] {
        let people = try people(
            includeHidden: request.includeHidden, includeUnnamed: request.includeUnnamed,
            unnamedOnly: request.unnamedOnly, minFaces: request.minFaces,
            detectionKinds: request.detectionKinds, limit: request.limit
        )
        guard !people.isEmpty else { return [] }
        let sql = try cropCandidateQuery(visible: Self.visibleAssets(includeHidden: request.includeHidden))
        return try people.map { person in
            let candidates = try store.rows(sql, [person.id]) { row in
                let geometry = PhotoDetectionGeometry(
                    width: row.integer("assetWidth") ?? 0, height: row.integer("assetHeight") ?? 0
                )
                return PhotosFaceCropCandidate(
                    assetID: row.string("assetUUID")?.uppercased() ?? "",
                    faceBox: geometry.face(row), bodyBox: geometry.body(row),
                    captureDate: row.date("captureDate"), duplicateGroup: row.integer64("duplicateGroup")
                )
            }
            return PhotosFaceCropExporter.Cluster(person: person, candidates: candidates)
        }
    }

    private func cropCandidateQuery(visible: String) throws -> String {
        let ranking = try SampleRanking(store)
        // Take the best face from each asset. Keep all members of a perceptual group so a local
        // member can fill in for a higher-ranked iCloud-only member.
        return """
            WITH candidates AS (
                SELECT \(ranking.geometry), \(ranking.projection), a.ZWIDTH AS assetWidth, a.ZHEIGHT AS assetHeight,
                       a.ZDATECREATED AS captureDate
                \(Self.membershipJoin) JOIN ZASSET a ON a.Z_PK = f.ZASSETFORFACE
                WHERE p.ZPERSONUUID = ? COLLATE NOCASE AND \(Self.visibleFace) AND \(visible)
                  AND length(trim(a.ZUUID)) > 0
            ), ranked AS (
                SELECT *, row_number() OVER (PARTITION BY assetKey ORDER BY \(SampleRanking.order)) AS sampleRank
                FROM candidates
            )
            SELECT * FROM ranked WHERE sampleRank = 1 ORDER BY \(SampleRanking.order)
            """
    }

    private struct SampleRanking {
        static let order = """
            hidden ASC, personal DESC, hasLocalImage DESC, isScreenshot ASC, usableFace DESC, \
            quality DESC, size DESC, upper(assetUUID), faceKey
            """
        private static let localImageColumns: Set<String> = [
            "ZASSET", "ZLOCALAVAILABILITY", "ZRESOURCETYPE", "ZUNORIENTEDWIDTH", "ZUNORIENTEDHEIGHT"
        ]
        let projection: String
        /// Face and optional body columns read by `PhotoDetectionGeometry`.
        let geometry: String

        init(_ store: PhotosSQLiteStore) throws {
            let assets = try store.columns(in: "ZASSET")
            let faces = try store.columns(in: "ZDETECTEDFACE")
            let scope = PhotosModelConstants.assetScope(
                bundleScope: assets.contains("ZBUNDLESCOPE") ? "a.ZBUNDLESCOPE" : "NULL",
                savedAssetType: assets.contains("ZSAVEDASSETTYPE") ? "a.ZSAVEDASSETTYPE" : "NULL",
                collectionShare: assets.contains("ZCOLLECTIONSHARE") ? "a.ZCOLLECTIONSHARE" : "NULL"
            )
            let quality = faces.contains("ZQUALITY") ? "f.ZQUALITY" : "NULL"
            let duplicateGroup = assets.contains("ZDUPLICATEPERCEPTUALMATCHINGALBUM")
                ? "a.ZDUPLICATEPERCEPTUALMATCHINGALBUM" : "NULL"
            // A local image derivative (resource type 0) of 512 px or more; table thumbnails are type 14.
            let hasLocalImage = try Self.localImageColumns.isSubset(of: store.columns(in: "ZINTERNALRESOURCE")) ? """
                EXISTS (SELECT 1 FROM ZINTERNALRESOURCE r WHERE r.ZASSET = a.Z_PK
                  AND r.ZLOCALAVAILABILITY = 1 AND r.ZRESOURCETYPE = 0
                  AND max(coalesce(r.ZUNORIENTEDWIDTH, 0), coalesce(r.ZUNORIENTEDHEIGHT, 0)) >= 512)
                """ : "0"
            let isScreenshot = assets.contains("ZKINDSUBTYPE") ? "coalesce(a.ZKINDSUBTYPE, 0) = 10" : "0"
            let longEdge = assets.isSuperset(of: ["ZWIDTH", "ZHEIGHT"])
                ? "max(coalesce(a.ZWIDTH, 0), coalesce(a.ZHEIGHT, 0))" : "0"
            // A face at least 160 px across, or 8% of the long edge when the dimensions are unknown.
            let usableFace = """
                CASE WHEN \(longEdge) > 0 THEN f.ZSIZE * \(longEdge) >= 160 ELSE f.ZSIZE >= 0.08 END
                """
            let body = ["ZBODYCENTERX", "ZBODYCENTERY", "ZBODYWIDTH", "ZBODYHEIGHT"]
                .map { faces.contains($0) ? "f.\($0)" : "NULL AS \($0)" }
            geometry = (["f.ZSIZE", "f.ZCENTERX", "f.ZCENTERY"] + body).joined(separator: ", ")
            projection = """
                a.ZUUID AS assetUUID, coalesce(a.ZHIDDEN, 0) AS hidden,
                (\(scope) = '\(PhotoAssetScope.personal.rawValue)') AS personal,
                \(hasLocalImage) AS hasLocalImage, (\(isScreenshot)) AS isScreenshot,
                coalesce(\(usableFace), 0) AS usableFace,
                \(quality) AS quality, f.ZSIZE AS size, f.Z_PK AS faceKey,
                a.Z_PK AS assetKey, \(duplicateGroup) AS duplicateGroup
                """
        }
    }

    func detections(assetKey: Int, asset: PhotoSQLRow) throws -> [PhotoDetectedPerson] {
        let geometry = PhotoDetectionGeometry(
            width: asset.integer("ZWIDTH") ?? 0, height: asset.integer("ZHEIGHT") ?? 0
        )
        return try store.rows("""
            SELECT f.*, p.ZPERSONUUID, \(Self.displayName) AS displayName,
                   p.ZDETECTIONTYPE AS personType, \(Self.named) AS named,
                   nullif(trim(p.ZPERSONUUID, \(Self.whitespace)), '') AS clusterId
            FROM ZDETECTEDFACE f LEFT JOIN ZPERSON p ON p.Z_PK = f.ZPERSONFORFACE
            WHERE f.ZASSETFORFACE = ? AND \(Self.visibleFace)
            ORDER BY f.Z_PK
            """, [String(assetKey)]) { row in
                let named = row.integer("named") == 1
                let kind = Self.kind(row.integer("ZDETECTIONTYPE") ?? row.integer("personType"))
                return PhotoDetectedPerson(
                    personId: named ? row.string("ZPERSONUUID")?.uppercased() : nil,
                    displayName: named ? row.string("displayName") : nil, detectionKind: kind,
                    faceBox: geometry.face(row), bodyBox: geometry.body(row),
                    clusterId: row.string("clusterId")?.uppercased()
                )
            }
    }

    private static let detectionKinds: [Int: PhotoPersonDetectionKind] = [1: .human, 2: .pet, 3: .dog, 4: .cat]

    private static func kind(_ value: Int?) -> PhotoPersonDetectionKind {
        value.flatMap { detectionKinds[$0] } ?? .unknown
    }
}

/// `Photos.sqlite` stores asset dimensions and detection boxes in the displayed orientation with a
/// bottom-left origin for every EXIF orientation, so only the vertical axis flips.
private struct PhotoDetectionGeometry {
    let width: Int
    let height: Int

    func face(_ row: PhotoSQLRow) -> PhotoBoundingBox? {
        guard width > 0, height > 0, let size = row.number("ZSIZE") else { return nil }
        let diameter = size * Double(max(width, height))
        return box(row.number("ZCENTERX"), row.number("ZCENTERY"),
                   width: diameter / Double(width), height: diameter / Double(height))
    }

    func body(_ row: PhotoSQLRow) -> PhotoBoundingBox? {
        guard let width = row.number("ZBODYWIDTH"), let height = row.number("ZBODYHEIGHT") else { return nil }
        return box(row.number("ZBODYCENTERX"), row.number("ZBODYCENTERY"), width: width, height: height)
    }

    private func box(
        _ centerX: Double?, _ centerY: Double?, width extentWidth: Double, height extentHeight: Double
    ) -> PhotoBoundingBox? {
        guard let centerX, let centerY, centerX.isFinite, centerY.isFinite,
              extentWidth.isFinite, extentHeight.isFinite, extentWidth > 0, extentHeight > 0 else { return nil }
        let displayY = 1 - centerY
        let left = max(0, centerX - extentWidth / 2)
        let right = min(1, centerX + extentWidth / 2)
        let top = max(0, displayY - extentHeight / 2)
        let bottom = min(1, displayY + extentHeight / 2)
        guard left < right, top < bottom else { return nil }
        let pixelLeft = pixel(left, extent: width, rule: .down)
        let pixelTop = pixel(top, extent: height, rule: .down)
        let pixelRight = pixel(right, extent: width, rule: .up)
        let pixelBottom = pixel(bottom, extent: height, rule: .up)
        return PhotoBoundingBox(
            originX: left, originY: top, width: right - left, height: bottom - top,
            pixelX: pixelLeft, pixelY: pixelTop,
            pixelWidth: pixelLeft.flatMap { start in pixelRight.map { $0 - start } },
            pixelHeight: pixelTop.flatMap { start in pixelBottom.map { $0 - start } }
        )
    }

    private func pixel(_ value: Double, extent: Int, rule: FloatingPointRoundingRule) -> Int? {
        guard extent > 0 else { return nil }
        return Int(exactly: (value * Double(extent)).rounded(rule))
    }
}
