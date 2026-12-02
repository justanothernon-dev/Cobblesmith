import Foundation
import GrannyCore
import SQLite3

enum SyntheticPhotosSchemaBand: CaseIterable, Sendable {
    case band260
    case band261
    case band270
    case band273

    var modelVersion: Int {
        switch self {
        case .band260: 19_063
        case .band261: 19_607
        case .band270: 270_008_501
        case .band273: 270_300_300
        }
    }

    var genericAlbumEnt: Int {
        switch self {
        case .band260: 31
        case .band261: 32
        case .band270: 33
        case .band273: 34
        }
    }

    var albumEnt: Int { genericAlbumEnt + 1 }
    var cloudSharedAlbumEnt: Int { genericAlbumEnt + 2 }

    var folderEnt: Int {
        switch self {
        case .band260: 40
        case .band261: 41
        case .band270: 42
        case .band273: 43
        }
    }

    var keywordEnt: Int {
        switch self {
        case .band260: 51
        case .band261: 52
        case .band270: 53
        case .band273: 54
        }
    }

    var shareEnt: Int {
        switch self {
        case .band260: 65
        case .band261: 66
        case .band270: 71
        case .band273: 72
        }
    }

    var collectionShareEnt: Int { shareEnt + 1 }

    var isMacOS27OrNewer: Bool {
        self == .band270 || self == .band273
    }
}

struct SyntheticAssetSeed {
    var primaryKey: Int
    var uuid: String
    var filename: String
    var originalFilename: String
    var directory: String = "0"
    var kind: Int = 0
    var kindSubtype: Int = 0
    var uti: String = "public.heic"
    var width: Int = 4032
    var height: Int = 3024
    var orientation: Int = 1
    var duration: Double = 0
    var dateCreated: Double = 786_240_000
    var hidden: Int = 0
    var favorite: Int = 0
    var trashedState: Int = 0
    var adjustmentsState: Int = 0
    var cameraCaptureDevice: Int = 0
    var spatialType: Int = 0
    var latitude: Double = -180.0
    var longitude: Double = -180.0
    var avalancheUUID: String?
    var avalanchePickType: Int = 0
    var title: String?
    var caption: String?
    var keywords: [String] = []
    var rating: Int?
    var timezoneName: String? = "America/New_York"
    var timezoneOffset: Int? = -18_000
    var originalFileSize: Int64 = 1_048_576
}

enum PhotosSQLiteTestBuilder {
    private struct PrimaryKeyRow {
        let entityId: Int
        let name: String
        let superId: Int
    }

    static func makeLibraryBundle(
        in root: URL,
        name: String = "Synthetic.photoslibrary",
        band: SyntheticPhotosSchemaBand = .band261,
        journalMode: String = "WAL"
    ) throws -> URL {
        let bundleURL = root.appendingPathComponent(name, isDirectory: true)
        let dbDir = bundleURL.appendingPathComponent("database", isDirectory: true)
        try FileManager.default.createDirectory(at: dbDir, withIntermediateDirectories: true)
        let dbPath = dbDir.appendingPathComponent("Photos.sqlite").path
        let dbHandle = try openReadWrite(path: dbPath)
        defer { sqlite3_close(dbHandle) }

        try exec(dbHandle, "PRAGMA journal_mode = \(journalMode);")
        try createCoreSchema(dbHandle, band: band)
        try createAuxSchema(dbHandle)
        try createShareSchema(dbHandle, band: band)
        try insertMetadata(dbHandle, modelVersion: band.modelVersion)
        try insertPrimaryKeys(dbHandle, band: band)
        return bundleURL
    }

    static func openReadWrite(path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw GrannyError(code: "sqlite_open_failed", message: "Failed opening synthetic SQLite DB.")
        }
        return handle
    }

    static func exec(_ handle: OpaquePointer, _ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let resultCode = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard resultCode == SQLITE_OK else {
            let text = errorMessage.map { String(cString: $0) } ?? "SQLite error \(resultCode)"
            sqlite3_free(errorMessage)
            throw GrannyError(code: "sqlite_exec_failed", message: "\(text) in SQL: \(sql)")
        }
    }

    static func exec(bundle: URL, _ sql: String) throws {
        let handle = try openReadWrite(path: bundle.appendingPathComponent("database/Photos.sqlite").path)
        defer { sqlite3_close(handle) }
        try exec(handle, sql)
    }

    private static func createCoreSchema(_ handle: OpaquePointer, band: SyntheticPhotosSchemaBand) throws {
        let ratingCol = band.isMacOS27OrNewer ? ", ZRATING INTEGER" : ""
        let gaEnt = band.genericAlbumEnt
        let albEnt = band.albumEnt
        let kwEnt = band.keywordEnt
        let ddl = """
        CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR, Z_PLIST BLOB);
        CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
        CREATE TABLE ZASSET (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZUUID VARCHAR, ZKIND INTEGER, ZKINDSUBTYPE INTEGER,
            ZUNIFORMTYPEIDENTIFIER VARCHAR, ZDIRECTORY VARCHAR, ZFILENAME VARCHAR,
            ZWIDTH INTEGER, ZHEIGHT INTEGER, ZORIENTATION INTEGER, ZDURATION FLOAT,
            ZDATECREATED TIMESTAMP, ZMODIFICATIONDATE TIMESTAMP, ZADDEDDATE TIMESTAMP,
            ZADJUSTMENTTIMESTAMP TIMESTAMP, ZHIDDEN INTEGER, ZFAVORITE INTEGER,
            ZTRASHEDSTATE INTEGER, ZTRASHEDDATE TIMESTAMP, ZVISIBILITYSTATE INTEGER DEFAULT 0,
            ZSAVEDASSETTYPE INTEGER DEFAULT 3, ZADJUSTMENTSSTATE INTEGER DEFAULT 0,
            ZLATITUDE FLOAT, ZLONGITUDE FLOAT, ZAVALANCHEUUID VARCHAR, ZAVALANCHEPICKTYPE INTEGER,
            ZDEPTHTYPE INTEGER DEFAULT 0, ZHDRTYPE INTEGER DEFAULT 0, ZSPATIALTYPE INTEGER DEFAULT 0,
            ZADDITIONALATTRIBUTES INTEGER, ZEXTENDEDATTRIBUTES INTEGER,
            ZCOLLECTIONSHARE INTEGER, ZLIBRARYSCOPE INTEGER, ZMOMENTSHARE INTEGER, ZMASTER INTEGER\(ratingCol)
        );
        CREATE TABLE ZADDITIONALASSETATTRIBUTES (
            Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZORIGINALFILENAME VARCHAR, ZORIGINALFILESIZE INTEGER,
            ZORIGINALSTABLEHASH VARCHAR, ZORIGINALHASH BLOB, ZORIGINALRESOURCECHOICE INTEGER,
            ZORIGINALWIDTH INTEGER, ZORIGINALHEIGHT INTEGER, ZORIGINALORIENTATION INTEGER,
            ZTITLE VARCHAR, ZCAMERACAPTUREDEVICE INTEGER DEFAULT 0,
            ZTIMEZONEOFFSET INTEGER, ZINFERREDTIMEZONEOFFSET INTEGER, ZTIMEZONENAME VARCHAR,
            ZEXIFTIMESTAMPSTRING VARCHAR, ZASSETDESCRIPTION INTEGER, ZUNMANAGEDADJUSTMENT INTEGER,
            ZREVERSELOCATIONDATA BLOB, ZREVERSELOCATIONDATAISVALID INTEGER DEFAULT 0
        );
        CREATE TABLE ZASSETDESCRIPTION (Z_PK INTEGER PRIMARY KEY, ZLONGDESCRIPTION VARCHAR);
        CREATE TABLE ZKEYWORD (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZTITLE VARCHAR);
        CREATE TABLE Z_1KEYWORDS (Z_1ASSETATTRIBUTES INTEGER, Z_\(kwEnt)KEYWORDS INTEGER);
        CREATE TABLE ZGENERICALBUM (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZUUID VARCHAR, ZTITLE VARCHAR, ZKIND INTEGER,
            ZPARENTFOLDER INTEGER, Z_FOK_PARENTFOLDER INTEGER, ZTRASHEDSTATE INTEGER DEFAULT 0,
            ZCREATIONDATE TIMESTAMP, ZSTARTDATE TIMESTAMP, ZENDDATE TIMESTAMP,
            ZCUSTOMSORTASCENDING INTEGER, ZCUSTOMSORTKEY INTEGER, ZCUSTOMKEYASSET INTEGER,
            ZCLOUDOWNERHASHEDPERSONID VARCHAR, ZCLOUDOWNERFULLNAME VARCHAR
        );
        CREATE TABLE Z_\(albEnt)ASSETS (Z_\(albEnt)ALBUMS INTEGER, Z_3ASSETS INTEGER, Z_FOK_3ASSETS INTEGER);
        CREATE TABLE ZALBUMLIST (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZUUID VARCHAR);
        CREATE TABLE Z_\(gaEnt)ALBUMLISTS (Z_\(gaEnt)ALBUMS INTEGER, Z_2ALBUMLISTS INTEGER, Z_FOK_\(gaEnt)ALBUMS INT);
        CREATE TABLE Z_\(gaEnt)KEYASSETS (
            Z_\(gaEnt)ALBUMSBEINGKEYASSETS INTEGER, Z_3KEYASSETS INTEGER, Z_FOK_3KEYASSETS INTEGER
        );
        """
        try exec(handle, ddl)
    }

    private static func createAuxSchema(_ handle: OpaquePointer) throws {
        let ddl = """
        CREATE TABLE ZINTERNALRESOURCE (
            Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZDATASTORECLASSID INTEGER DEFAULT 0,
            ZDATASTORESUBTYPE INTEGER, ZRESOURCETYPE INTEGER, ZVERSION INTEGER DEFAULT 0,
            ZRECIPEID INTEGER DEFAULT 0, ZCOMPACTUTI VARCHAR, ZDATALENGTH INTEGER,
            ZFINGERPRINT VARCHAR, ZSTABLEHASH VARCHAR, ZLOCALAVAILABILITY INTEGER DEFAULT 1,
            ZREMOTEAVAILABILITY INTEGER DEFAULT 0, ZCLOUDLOCALSTATE INTEGER DEFAULT 0,
            ZFILESYSTEMBOOKMARK INTEGER, ZFILESYSTEMVOLUME INTEGER
        );
        CREATE TABLE ZEXTENDEDATTRIBUTES (
            Z_PK INTEGER PRIMARY KEY, ZASSET INTEGER, ZCAMERAMAKE VARCHAR, ZCAMERAMODEL VARCHAR,
            ZLENSMODEL VARCHAR, ZISO INTEGER, ZAPERTURE FLOAT, ZSHUTTERSPEED FLOAT,
            ZFOCALLENGTH FLOAT, ZFOCALLENGTHIN35MM INTEGER, ZFLASHFIRED INTEGER,
            ZCODEC VARCHAR, ZBITRATE INTEGER, ZFPS FLOAT, ZDURATION FLOAT,
            ZLATITUDE FLOAT, ZLONGITUDE FLOAT
        );
        CREATE TABLE ZUNMANAGEDADJUSTMENT (
            Z_PK INTEGER PRIMARY KEY, ZADJUSTMENTFORMATIDENTIFIER VARCHAR,
            ZADJUSTMENTFORMATVERSION VARCHAR, ZADJUSTMENTTIMESTAMP TIMESTAMP, ZADJUSTMENTRENDERTYPES INTEGER
        );
        CREATE TABLE ZPERSON (
            Z_PK INTEGER PRIMARY KEY, ZPERSONUUID VARCHAR, ZFULLNAME VARCHAR, ZDISPLAYNAME VARCHAR,
            ZFACECOUNT INTEGER DEFAULT 0, ZKEYFACE INTEGER, ZTYPE INTEGER DEFAULT 0,
            ZMANUALORDER INTEGER, ZDETECTIONTYPE INTEGER DEFAULT 1, ZVERIFIEDTYPE INTEGER DEFAULT 1
        );
        CREATE TABLE ZDETECTEDFACE (
            Z_PK INTEGER PRIMARY KEY, ZUUID VARCHAR, ZASSETFORFACE INTEGER, ZPERSONFORFACE INTEGER,
            ZCENTERX FLOAT, ZCENTERY FLOAT, ZSIZE FLOAT, ZSOURCEWIDTH INTEGER, ZSOURCEHEIGHT INTEGER,
            ZHIDDEN INTEGER DEFAULT 0, ZISINTRASH INTEGER DEFAULT 0, ZDETECTIONTYPE INTEGER DEFAULT 1,
            ZMANUAL INTEGER DEFAULT 0, ZQUALITY FLOAT, ZBODYCENTERX FLOAT, ZBODYCENTERY FLOAT,
            ZBODYWIDTH FLOAT, ZBODYHEIGHT FLOAT
        );
        """
        try exec(handle, ddl)
    }

    private static func createShareSchema(_ handle: OpaquePointer, band: SyntheticPhotosSchemaBand) throws {
        let roleCols = band.isMacOS27OrNewer
            ? "ZCPLROLE INTEGER, ZCPLPERMISSION INTEGER, Z\(band.shareEnt)_SHARE INTEGER"
            : "ZROLE INTEGER, ZPERMISSION INTEGER, Z\(band.shareEnt)_SHARE INTEGER"
        let ddl = """
        CREATE TABLE ZSHARE (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZUUID VARCHAR, ZTITLE VARCHAR,
            ZTRASHEDSTATE INTEGER DEFAULT 0, ZCLOUDLOCALSTATE INTEGER DEFAULT 0,
            ZCREATIONDATE TIMESTAMP, ZSTARTDATE TIMESTAMP, ZENDDATE TIMESTAMP,
            ZCUSTOMSORTKEY INTEGER, ZCUSTOMSORTASCENDING INTEGER
        );
        CREATE TABLE ZSHAREPARTICIPANT (
            Z_PK INTEGER PRIMARY KEY, ZSHARE INTEGER, ZEMAILADDRESS VARCHAR, ZPHONENUMBER VARCHAR,
            ZUSERIDENTIFIER VARCHAR, ZHASHEDPERSONID VARCHAR, ZISCURRENTUSER INTEGER DEFAULT 0,
            ZNAMECOMPONENTS BLOB, \(roleCols)
        );
        CREATE TABLE ZCLOUDSHAREDCOMMENT (
            Z_PK INTEGER PRIMARY KEY, ZUUID VARCHAR, ZISLIKE INTEGER DEFAULT 0,
            ZISMYCOMMENT INTEGER DEFAULT 0, ZCOMMENTDATE TIMESTAMP, ZCOMMENTCLIENTDATE TIMESTAMP,
            ZCOMMENTTEXT VARCHAR, ZCOMMENTERHASHEDPERSONID VARCHAR, ZCOMMENTEDASSET INTEGER,
            ZLIKEDASSET INTEGER, ZSHAREPARTICIPANT INTEGER, ZISCAPTION INTEGER DEFAULT 0,
            ZISBATCHCOMMENT INTEGER DEFAULT 0, ZCLOUDDELETESTATE INTEGER DEFAULT 0,
            ZCLOUDLOCALSTATE INTEGER DEFAULT 0
        );
        """
        try exec(handle, ddl)
    }

    static func insertMetadata(_ handle: OpaquePointer, modelVersion: Int) throws {
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: ["PLModelVersion": modelVersion],
            format: .binary,
            options: 0
        )
        var stmt: OpaquePointer?
        let sql = "INSERT INTO Z_METADATA (Z_VERSION, Z_UUID, Z_PLIST) VALUES (1, 'SYNTH-META', ?);"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw GrannyError(code: "sqlite_prepare_failed", message: "Failed preparing Z_METADATA insert.")
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = plistData.withUnsafeBytes { rawBuffer in
            sqlite3_bind_blob(stmt, 1, rawBuffer.baseAddress, Int32(plistData.count), transient)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw GrannyError(code: "sqlite_step_failed", message: "Failed inserting Z_METADATA.")
        }
    }

    private static func insertPrimaryKeys(_ handle: OpaquePointer, band: SyntheticPhotosSchemaBand) throws {
        let rows: [PrimaryKeyRow] = [
            PrimaryKeyRow(entityId: 1, name: "AdditionalAssetAttributes", superId: 0),
            PrimaryKeyRow(entityId: 2, name: "AlbumList", superId: 0),
            PrimaryKeyRow(entityId: 3, name: "Asset", superId: 0),
            PrimaryKeyRow(entityId: band.genericAlbumEnt, name: "GenericAlbum", superId: 0),
            PrimaryKeyRow(entityId: band.albumEnt, name: "Album", superId: band.genericAlbumEnt),
            PrimaryKeyRow(entityId: band.cloudSharedAlbumEnt, name: "CloudSharedAlbum", superId: band.albumEnt),
            PrimaryKeyRow(entityId: band.folderEnt, name: "Folder", superId: band.genericAlbumEnt),
            PrimaryKeyRow(entityId: band.keywordEnt, name: "Keyword", superId: 0),
            PrimaryKeyRow(entityId: band.shareEnt, name: "Share", superId: 0),
            PrimaryKeyRow(entityId: band.collectionShareEnt, name: "CollectionShare", superId: band.shareEnt)
        ]
        for row in rows {
            let sql = "INSERT INTO Z_PRIMARYKEY (Z_ENT, Z_NAME, Z_SUPER, Z_MAX) "
                + "VALUES (\(row.entityId), '\(row.name)', \(row.superId), 100);"
            try exec(handle, sql)
        }
    }
}
