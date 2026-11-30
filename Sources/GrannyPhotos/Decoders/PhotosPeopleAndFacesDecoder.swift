// Copyright (c) 2019-2026 Rhet Turnbull
// Face relationships and orientation geometry adapted from osxphotos (MIT).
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
    private static let visibleFace = "coalesce(f.ZISINTRASH, 0) = 0 AND coalesce(f.ZHIDDEN, 0) = 0"
    private static let whitespace = "char(9, 10, 11, 12, 13, 32)"
    private static let fullName = "trim(p.ZFULLNAME, \(whitespace))"
    private static let named = "\(fullName) NOT IN ('', '_UNKNOWN_')"
    static let visibleNamedFace = "\(visibleFace) AND \(named)"
    static let displayName = "coalesce(nullif(trim(p.ZDISPLAYNAME, \(whitespace)), ''), \(fullName))"

    func people(includeHidden: Bool) throws -> [PhotoPersonInfo] {
        let visible = includeHidden ? "" : "AND a.ZHIDDEN = 0"
        return try store.rows("""
            SELECT p.*, \(Self.displayName) AS displayName, count(DISTINCT a.Z_PK) AS assetCount
            \(Self.membershipJoin) JOIN ZASSET a ON a.Z_PK = f.ZASSETFORFACE
            WHERE \(Self.visibleNamedFace)
              AND a.ZTRASHEDSTATE = 0 \(visible) AND length(trim(p.ZPERSONUUID)) > 0
            GROUP BY p.Z_PK
            ORDER BY (p.ZTYPE = 1) DESC, CASE WHEN p.ZTYPE = 1 THEN p.ZMANUALORDER END,
                     displayName COLLATE NOCASE, p.ZPERSONUUID
            """) { row in
                let favorite = row.integer("ZTYPE") == 1
                return PhotoPersonInfo(
                    id: row.string("ZPERSONUUID")?.uppercased() ?? "", displayName: row.string("displayName") ?? "",
                    fullName: row.string("ZFULLNAME"), detectionKind: Self.kind(row.integer("ZDETECTIONTYPE")),
                    isFavorite: favorite, favoriteOrder: favorite ? row.integer("ZMANUALORDER") : nil,
                    assetCount: row.integer("assetCount") ?? 0
                )
            }
    }

    func detections(assetKey: Int, asset: PhotoSQLRow) throws -> [PhotoDetectedPerson] {
        let orientation = asset.integer("ZORIENTATION") ?? 1
        let width = asset.integer("ZWIDTH") ?? 0
        let height = asset.integer("ZHEIGHT") ?? 0
        return try store.rows("""
            SELECT f.*, p.ZPERSONUUID, \(Self.displayName) AS displayName,
                   p.ZDETECTIONTYPE AS personType, \(Self.named) AS named
            FROM ZDETECTEDFACE f LEFT JOIN ZPERSON p ON p.Z_PK = f.ZPERSONFORFACE
            WHERE f.ZASSETFORFACE = ? AND \(Self.visibleFace)
            ORDER BY f.Z_PK
            """, [String(assetKey)]) { row in
                let named = row.integer("named") == 1
                let kind = Self.kind(row.integer("ZDETECTIONTYPE") ?? row.integer("personType"))
                let geometry = PhotoDetectionGeometry(orientation: orientation, width: width, height: height)
                return PhotoDetectedPerson(
                    personId: named ? row.string("ZPERSONUUID")?.uppercased() : nil,
                    displayName: named ? row.string("displayName") : nil, detectionKind: kind,
                    faceBox: geometry.face(row), bodyBox: geometry.body(row)
                )
            }
    }

    private static func kind(_ value: Int?) -> PhotoPersonDetectionKind {
        switch value {
        case 1: .human
        case 2: .pet
        case 3: .dog
        case 4: .cat
        default: .unknown
        }
    }
}

private struct PhotoDetectionGeometry {
    let orientation: Int
    let width: Int
    let height: Int

    private var swapsAxes: Bool { (5...8).contains(orientation) }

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

    private func center(_ centerX: Double, _ centerY: Double) -> (Double, Double) {
        switch orientation {
        case 2: (1 - centerX, 1 - centerY)
        case 3: (1 - centerX, centerY)
        case 4: (centerX, centerY)
        case 5: (1 - centerY, centerX)
        case 6: (1 - centerY, 1 - centerX)
        case 7: (centerY, 1 - centerX)
        case 8: (centerY, centerX)
        default: (centerX, 1 - centerY)
        }
    }

    private func box(
        _ centerX: Double?, _ centerY: Double?, width extentWidth: Double, height extentHeight: Double
    ) -> PhotoBoundingBox? {
        guard let centerX, let centerY, centerX.isFinite, centerY.isFinite,
              extentWidth.isFinite, extentHeight.isFinite, extentWidth > 0, extentHeight > 0 else { return nil }
        let (displayX, displayY) = center(centerX, centerY)
        let (boxWidth, boxHeight) = swapsAxes ? (extentHeight, extentWidth) : (extentWidth, extentHeight)
        let left = max(0, displayX - boxWidth / 2)
        let right = min(1, displayX + boxWidth / 2)
        let top = max(0, displayY - boxHeight / 2)
        let bottom = min(1, displayY + boxHeight / 2)
        guard left < right, top < bottom else { return nil }
        let pixelWidth = swapsAxes ? height : width
        let pixelHeight = swapsAxes ? width : height
        let pixelLeft = pixel(left, extent: pixelWidth, rule: .down)
        let pixelTop = pixel(top, extent: pixelHeight, rule: .down)
        let pixelRight = pixel(right, extent: pixelWidth, rule: .up)
        let pixelBottom = pixel(bottom, extent: pixelHeight, rule: .up)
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
