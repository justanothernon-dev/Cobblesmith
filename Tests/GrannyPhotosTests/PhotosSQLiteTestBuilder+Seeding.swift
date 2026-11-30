import Foundation
import GrannyCore
import SQLite3

struct SyntheticFolderSeed {
    var primaryKey: Int
    var uuid: String
    var title: String
    var kind: Int = 4000
    var parentPrimaryKey: Int?
    var trashedState: Int = 0
}

struct SyntheticUserAlbumSeed {
    var primaryKey: Int
    var uuid: String
    var title: String
    var kind: Int = 2
    var parentPrimaryKey: Int?
    var trashedState: Int = 0
    var assetPrimaryKeys: [Int] = []
}

extension PhotosSQLiteTestBuilder {
    static func insertAsset(
        _ handle: OpaquePointer,
        band: SyntheticPhotosSchemaBand,
        seed: SyntheticAssetSeed
    ) throws {
        let burstSql = seed.avalancheUUID.map { "'\(escape($0))'" } ?? "NULL"
        let ratingCol = band.isMacOS27OrNewer ? ", ZRATING" : ""
        let ratingVal = band.isMacOS27OrNewer ? ", \(seed.rating.map(String.init) ?? "0")" : ""
        let rowKey = seed.primaryKey

        let assetSql = """
        INSERT INTO ZASSET (
            Z_PK, Z_ENT, ZUUID, ZKIND, ZKINDSUBTYPE, ZUNIFORMTYPEIDENTIFIER, ZDIRECTORY, ZFILENAME,
            ZWIDTH, ZHEIGHT, ZORIENTATION, ZDURATION, ZDATECREATED, ZMODIFICATIONDATE, ZADDEDDATE,
            ZHIDDEN, ZFAVORITE, ZTRASHEDSTATE, ZVISIBILITYSTATE, ZSAVEDASSETTYPE, ZADJUSTMENTSSTATE,
            ZLATITUDE, ZLONGITUDE, ZAVALANCHEUUID, ZAVALANCHEPICKTYPE, ZSPATIALTYPE,
            ZADDITIONALATTRIBUTES\(ratingCol)
        ) VALUES (
            \(rowKey), 3, '\(escape(seed.uuid))', \(seed.kind), \(seed.kindSubtype), '\(escape(seed.uti))',
            '\(escape(seed.directory))', '\(escape(seed.filename))', \(seed.width), \(seed.height),
            \(seed.orientation), \(seed.duration), \(seed.dateCreated), \(seed.dateCreated), \(seed.dateCreated),
            \(seed.hidden), \(seed.favorite), \(seed.trashedState), 0, 3, \(seed.adjustmentsState),
            \(seed.latitude), \(seed.longitude), \(burstSql), \(seed.avalanchePickType), \(seed.spatialType),
            \(rowKey)\(ratingVal)
        );
        """
        try exec(handle, assetSql)
        try insertAssetAttributesAndKeywords(handle, band: band, seed: seed)
    }

    private static func insertAssetAttributesAndKeywords(
        _ handle: OpaquePointer,
        band: SyntheticPhotosSchemaBand,
        seed: SyntheticAssetSeed
    ) throws {
        let rowKey = seed.primaryKey
        var descriptionPKSql = "NULL"
        if let caption = seed.caption {
            let escapedCaption = escape(caption)
            try exec(
                handle,
                "INSERT INTO ZASSETDESCRIPTION (Z_PK, ZLONGDESCRIPTION) VALUES (\(rowKey), '\(escapedCaption)');"
            )
            descriptionPKSql = "\(rowKey)"
        }
        let titleSql = seed.title.map { "'\(escape($0))'" } ?? "NULL"
        let tzNameSql = seed.timezoneName.map { "'\(escape($0))'" } ?? "NULL"
        let tzOffsetSql = seed.timezoneOffset.map(String.init) ?? "NULL"

        let attrSql = """
        INSERT INTO ZADDITIONALASSETATTRIBUTES (
            Z_PK, ZASSET, ZORIGINALFILENAME, ZORIGINALFILESIZE, ZORIGINALWIDTH, ZORIGINALHEIGHT,
            ZORIGINALORIENTATION, ZTITLE, ZCAMERACAPTUREDEVICE, ZTIMEZONEOFFSET, ZTIMEZONENAME,
            ZASSETDESCRIPTION
        ) VALUES (
            \(rowKey), \(rowKey), '\(escape(seed.originalFilename))', \(seed.originalFileSize),
            \(seed.width), \(seed.height), \(seed.orientation), \(titleSql), \(seed.cameraCaptureDevice),
            \(tzOffsetSql), \(tzNameSql), \(descriptionPKSql)
        );
        """
        try exec(handle, attrSql)

        for keyword in seed.keywords {
            let kwPK = try ensureKeyword(handle, band: band, title: keyword)
            let kwCol = "Z_\(band.keywordEnt)KEYWORDS"
            try exec(
                handle,
                "INSERT INTO Z_1KEYWORDS (Z_1ASSETATTRIBUTES, \(kwCol)) VALUES (\(rowKey), \(kwPK));"
            )
        }
    }

    static func insertFolder(
        _ handle: OpaquePointer,
        band: SyntheticPhotosSchemaBand,
        seed: SyntheticFolderSeed
    ) throws {
        let parentSql = seed.parentPrimaryKey.map(String.init) ?? "NULL"
        let sql = """
        INSERT INTO ZGENERICALBUM (Z_PK, Z_ENT, ZUUID, ZTITLE, ZKIND, ZPARENTFOLDER, ZTRASHEDSTATE)
        VALUES (\(seed.primaryKey), \(band.folderEnt), '\(escape(seed.uuid))', '\(escape(seed.title))',
                \(seed.kind), \(parentSql), \(seed.trashedState));
        """
        try exec(handle, sql)
    }

    static func insertUserAlbum(
        _ handle: OpaquePointer,
        band: SyntheticPhotosSchemaBand,
        seed: SyntheticUserAlbumSeed
    ) throws {
        let parentSql = seed.parentPrimaryKey.map(String.init) ?? "NULL"
        let sql = """
        INSERT INTO ZGENERICALBUM (Z_PK, Z_ENT, ZUUID, ZTITLE, ZKIND, ZPARENTFOLDER, ZTRASHEDSTATE)
        VALUES (\(seed.primaryKey), \(band.albumEnt), '\(escape(seed.uuid))', '\(escape(seed.title))',
                \(seed.kind), \(parentSql), \(seed.trashedState));
        """
        try exec(handle, sql)

        let joinTable = "Z_\(band.albumEnt)ASSETS"
        let albumCol = "Z_\(band.albumEnt)ALBUMS"
        for (idx, assetPK) in seed.assetPrimaryKeys.enumerated() {
            let orderVal = (idx + 1) * 1024
            try exec(
                handle,
                "INSERT INTO \(joinTable) (\(albumCol), Z_3ASSETS, Z_FOK_3ASSETS) "
                + "VALUES (\(seed.primaryKey), \(assetPK), \(orderVal));"
            )
        }
    }

    private static func ensureKeyword(
        _ handle: OpaquePointer,
        band: SyntheticPhotosSchemaBand,
        title: String
    ) throws -> Int {
        let escaped = escape(title)
        var stmt: OpaquePointer?
        let selectSql = "SELECT Z_PK FROM ZKEYWORD WHERE ZTITLE = '\(escaped)' LIMIT 1;"
        if sqlite3_prepare_v2(handle, selectSql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
        }
        try exec(
            handle,
            "INSERT INTO ZKEYWORD (Z_ENT, ZTITLE) VALUES (\(band.keywordEnt), '\(escaped)');"
        )
        return Int(sqlite3_last_insert_rowid(handle))
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }
}
