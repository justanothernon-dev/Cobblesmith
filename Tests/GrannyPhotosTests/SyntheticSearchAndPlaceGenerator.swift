import Foundation
import GrannyCore
import SQLite3

struct PSIEntry {
    let assetUUID: String
    let category: Int
    let text: String
}

struct LEOLexeme {
    let lexemeID: UInt32
    let category: Int
    let content: String
}

struct PlaceInfoSeed {
    let name: String
    let placeType: Int
    let area: Double
}

enum SyntheticSearchAndPlaceGenerator {
    static func createPSISearchDatabase(
        in libraryBundle: URL,
        entries: [PSIEntry]
    ) throws {
        let searchDir = libraryBundle.appendingPathComponent("database/search", isDirectory: true)
        try FileManager.default.createDirectory(at: searchDir, withIntermediateDirectories: true)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: searchDir.appendingPathComponent("psi.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
        CREATE TABLE assets (rowid INTEGER PRIMARY KEY, uuid_0 INTEGER, uuid_1 INTEGER);
        CREATE TABLE groups (
            rowid INTEGER PRIMARY KEY, category INTEGER, owning_groupid INTEGER DEFAULT 0,
            content_string TEXT, normalized_string TEXT, lookup_identifier TEXT
        );
        CREATE TABLE ga (rowid INTEGER PRIMARY KEY, groupid INTEGER, assetid INTEGER);
        """)

        var assetRowByUUID: [String: Int] = [:]
        for (idx, entry) in entries.enumerated() {
            let groupRow = idx + 1
            let assetRow: Int
            if let existing = assetRowByUUID[entry.assetUUID] {
                assetRow = existing
            } else {
                let nextRow = assetRowByUUID.count + 1
                let (half0, half1) = try splitUUIDIntoSignedHalves(entry.assetUUID)
                try PhotosSQLiteTestBuilder.exec(
                    handle, "INSERT INTO assets (rowid, uuid_0, uuid_1) VALUES (\(nextRow), \(half0), \(half1));"
                )
                assetRowByUUID[entry.assetUUID] = nextRow
                assetRow = nextRow
            }
            let escaped = PhotosSQLiteTestBuilder.escape(entry.text)
            let norm = PhotosSQLiteTestBuilder.escape(entry.text.lowercased())
            try PhotosSQLiteTestBuilder.exec(
                handle,
                "INSERT INTO groups (rowid, category, content_string, normalized_string, lookup_identifier) "
                + "VALUES (\(groupRow), \(entry.category), '\(escaped)' || char(0), '\(norm)', '');"
            )
            try PhotosSQLiteTestBuilder.exec(
                handle, "INSERT INTO ga (groupid, assetid) VALUES (\(groupRow), \(assetRow));"
            )
        }
    }

    static func createLEOSearchDatabase(
        in libraryBundle: URL,
        lexicon: [LEOLexeme],
        items: [(assetUUID: String, lexemeBlob: Data)]
    ) throws {
        let searchDir = libraryBundle.appendingPathComponent("database/search", isDirectory: true)
        try FileManager.default.createDirectory(at: searchDir, withIntermediateDirectories: true)
        let handle = try PhotosSQLiteTestBuilder.openReadWrite(
            path: searchDir.appendingPathComponent("leo.sqlite").path
        )
        defer { sqlite3_close(handle) }
        try PhotosSQLiteTestBuilder.exec(handle, """
        CREATE TABLE items (
            pk INTEGER PRIMARY KEY, identifier TEXT, type INTEGER, lexeme_ids BLOB,
            date_created REAL, change_timestamp REAL, lexeme_scores BLOB, thumbnail_info BLOB
        );
        CREATE TABLE lexicon (
            pk INTEGER PRIMARY KEY, lexeme_id INTEGER, type INTEGER, category INTEGER,
            content TEXT, identifier TEXT, score REAL
        );
        """)

        for (idx, lex) in lexicon.enumerated() {
            let escaped = PhotosSQLiteTestBuilder.escape(lex.content)
            try PhotosSQLiteTestBuilder.exec(
                handle,
                "INSERT INTO lexicon (pk, lexeme_id, type, category, content, identifier, score) "
                + "VALUES (\(idx + 1), \(lex.lexemeID), 1, \(lex.category), '\(escaped)', '', 1.0);"
            )
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, item) in items.enumerated() {
            var stmt: OpaquePointer?
            let sql = "INSERT INTO items (pk, identifier, type, lexeme_ids) VALUES (?, ?, 1, ?);"
            guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw GrannyError(code: "leo_prep_failed", message: "Failed preparing leo item insert.")
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, Int64(idx + 1))
            sqlite3_bind_text(stmt, 2, item.assetUUID, -1, transient)
            _ = item.lexemeBlob.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 3, raw.baseAddress, Int32(item.lexemeBlob.count), transient)
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw GrannyError(code: "leo_step_failed", message: "Failed inserting leo item.")
            }
        }
    }

    static func packLexemeIDs(_ ids: [UInt32], trailingExtraByte: UInt8? = nil) -> Data {
        var data = Data()
        for value in ids {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        if let trailingExtraByte { data.append(trailingExtraByte) }
        return data
    }

    static func splitUUIDIntoSignedHalves(_ uuidString: String) throws -> (Int64, Int64) {
        guard let uuid = UUID(uuidString: uuidString) else {
            throw GrannyError(code: "bad_uuid", message: "Invalid UUID \(uuidString)")
        }
        let bytes = withUnsafeBytes(of: uuid.uuid) { Array($0) }
        var firstUInt: UInt64 = 0
        var secondUInt: UInt64 = 0
        for idx in 0..<8 {
            firstUInt |= UInt64(bytes[idx]) << (UInt64(idx) * 8)
            secondUInt |= UInt64(bytes[8 + idx]) << (UInt64(idx) * 8)
        }
        return (Int64(bitPattern: firstUInt), Int64(bitPattern: secondUInt))
    }

    static func makePlaceArchive(
        placeInfos: [PlaceInfoSeed],
        addressString: String = "100 Harbor Way, Coastal City",
        city: String = "Coastal City",
        state: String = "NY",
        country: String = "United States",
        countryCode: String = "US",
        isHome: Bool = false
    ) throws -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.setClassName("PLRevGeoLocationInfo", for: ArchiveLocationInfo.self)
        archiver.setClassName("PLRevGeoMapItem", for: ArchiveMapItem.self)
        archiver.setClassName("PLRevGeoMapItemAdditionalPlaceInfo", for: ArchivePlaceInfo.self)
        archiver.setClassName("CNPostalAddress", for: ArchivePostalAddress.self)

        let encodedPlaces = placeInfos.map {
            ArchivePlaceInfo(name: $0.name, placeType: $0.placeType, area: $0.area)
        }
        let mapItem = ArchiveMapItem(sortedPlaceInfos: encodedPlaces, finalPlaceInfos: encodedPlaces)
        let postal = ArchivePostalAddress(city: city, state: state, country: country, isoCode: countryCode)
        let root = ArchiveLocationInfo(
            addressString: addressString, countryCode: countryCode,
            mapItem: mapItem, postalAddress: postal, isHome: isHome
        )
        archiver.encode(root, forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    static func makeUnknownClassArchive() -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.setClassName("UnexpectedPrivatePhotosRoot", for: ArchiveUnknownRoot.self)
        archiver.encode(ArchiveUnknownRoot(), forKey: NSKeyedArchiveRootObjectKey)
        archiver.finishEncoding()
        return archiver.encodedData
    }
}

@objc(GrannySynthArchiveUnknownRoot)
private final class ArchiveUnknownRoot: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    override init() { super.init() }
    required init?(coder: NSCoder) { super.init() }
    func encode(with coder: NSCoder) { coder.encode("x", forKey: "v") }
}

@objc(GrannySynthArchivePlaceInfo)
private final class ArchivePlaceInfo: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let name: String
    let placeType: Int
    let area: Double
    init(name: String, placeType: Int, area: Double) {
        self.name = name
        self.placeType = placeType
        self.area = area
    }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(name as NSString, forKey: "name")
        coder.encode(placeType, forKey: "placeType")
        coder.encode(0, forKey: "dominantOrderType")
        coder.encode(area, forKey: "area")
    }
}

@objc(GrannySynthArchiveMapItem)
private final class ArchiveMapItem: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let sortedPlaceInfos: [ArchivePlaceInfo]
    let finalPlaceInfos: [ArchivePlaceInfo]
    init(sortedPlaceInfos: [ArchivePlaceInfo], finalPlaceInfos: [ArchivePlaceInfo]) {
        self.sortedPlaceInfos = sortedPlaceInfos
        self.finalPlaceInfos = finalPlaceInfos
    }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(sortedPlaceInfos as NSArray, forKey: "sortedPlaceInfos")
        coder.encode(finalPlaceInfos as NSArray, forKey: "finalPlaceInfos")
    }
}

@objc(GrannySynthArchivePostalAddress)
private final class ArchivePostalAddress: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let city: String
    let state: String
    let country: String
    let isoCode: String
    init(city: String, state: String, country: String, isoCode: String) {
        self.city = city
        self.state = state
        self.country = country
        self.isoCode = isoCode
    }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(city as NSString, forKey: "_city")
        coder.encode(state as NSString, forKey: "_state")
        coder.encode(country as NSString, forKey: "_country")
        coder.encode(isoCode as NSString, forKey: "_ISOCountryCode")
    }
}

@objc(GrannySynthArchiveLocationInfo)
private final class ArchiveLocationInfo: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    let addressString: String
    let countryCode: String
    let mapItem: ArchiveMapItem
    let postalAddress: ArchivePostalAddress
    let isHome: Bool
    init(
        addressString: String, countryCode: String,
        mapItem: ArchiveMapItem, postalAddress: ArchivePostalAddress, isHome: Bool
    ) {
        self.addressString = addressString
        self.countryCode = countryCode
        self.mapItem = mapItem
        self.postalAddress = postalAddress
        self.isHome = isHome
    }
    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {
        coder.encode(addressString as NSString, forKey: "addressString")
        coder.encode(countryCode as NSString, forKey: "countryCode")
        coder.encode(mapItem, forKey: "mapItem")
        coder.encode(postalAddress, forKey: "postalAddress")
        coder.encode(isHome, forKey: "isHome")
    }
}
