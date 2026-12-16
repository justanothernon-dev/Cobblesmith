// Copyright 2025 Tijs Teulings
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PhotosDatabase.swift.
// Modified for Cobblesmith: read-only transactions, typed errors and schema-validated relationships.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import SmithCore
import SmithSQLite

/// Each operation owns its connection and reads one consistent view of the main file and WAL.
struct PhotosSQLiteStore {
    private static let policy = SmithSQLitePolicy(
        busyTimeoutMilliseconds: 100, maxBusyRetries: 1, retryBackoffMilliseconds: 50
    )

    private let connection: SmithSQLiteConnection

    static func read<T>(library: URL, _ body: (Self) throws -> T) throws -> T {
        try snapshot(path: library.appendingPathComponent("database/Photos.sqlite").path, body)
    }

    static func snapshot<T>(path: String, _ body: (Self) throws -> T) throws -> T {
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: path, policy: policy) { try body(Self(connection: $0)) }
        } catch let error as SmithSQLiteError {
            throw translate(error)
        }
    }

    func rows<T>(_ sql: String, _ bindings: [String] = [], map: (PhotoSQLRow) throws -> T) throws -> [T] {
        var values: [T] = []
        try forEachRow(sql, bindings) { values.append(try map($0)) }
        return values
    }

    func columns(in table: String) throws -> Set<String> {
        try connection.columns(in: table)
    }

    func forEachRow(_ sql: String, _ bindings: [String] = [], _ visit: (PhotoSQLRow) throws -> Void) throws {
        try connection.forEachRow(sql, bindings: bindings.map(SmithSQLiteValue.text)) { try visit(PhotoSQLRow($0)) }
    }

    private static var permissionError: SmithError {
        SmithError(code: "permission_denied", message: "Cannot read the Photo Library database.",
                    exitCode: .permissionOrGuardBlocked, missingPermission: "full_disk_access",
                    remediation: "Enable Full Disk Access for the app running cobble.")
    }

    private static func translate(_ error: SmithSQLiteError) -> SmithError {
        switch error {
        case .permissionDenied:
            return permissionError
        case .notFound:
            return SmithError(code: "not_found", message: "Photo Library database not found.", exitCode: .notFound)
        case .notReadOnly:
            return SmithError(code: "photos_database_not_readonly", message: "A read-only connection is required.",
                              exitCode: .permissionOrGuardBlocked)
        case .busy:
            return SmithError(code: "photos_database_busy", message: "The Photo Library database is busy.",
                              exitCode: .runtimeOrUncertainFailure)
        case let .unavailable(_, _, sqliteCode, _) where sqliteCode == nil:
            return SmithError(code: "photos_database_unavailable", message: "Cannot access the Photo Library database.",
                              exitCode: .runtimeOrUncertainFailure)
        case let .unavailable(_, _, sqliteCode, _):
            return unreadable(sqliteCode ?? 0)
        case let .readOnlyViolation(code, _), let .queryFailed(code, _):
            return unreadable(code)
        }
    }

    private static func unreadable(_ code: Int32) -> SmithError {
        SmithError(code: "photos_database_error", message: "Could not read the Photo Library (SQLite \(code)).",
                   exitCode: .runtimeOrUncertainFailure)
    }
}

/// Typed accessors over a copied `SmithSQLiteRow`.
struct PhotoSQLRow {
    private let row: SmithSQLiteRow

    init(_ row: SmithSQLiteRow) {
        self.row = row
    }

    func string(_ name: String) -> String? {
        switch row.value(name) {
        case let .text(text): text
        case let .integer(number): String(number)
        case let .real(number): String(number)
        default: nil
        }
    }

    func integer(_ name: String) -> Int? {
        row.int64(name).map(Int.init)
    }

    func integer64(_ name: String) -> Int64? {
        row.int64(name)
    }

    func number(_ name: String) -> Double? {
        row.double(name)
    }

    func date(_ name: String) -> Date? {
        row.dateSinceReferenceDate(name)
    }

    func blob(_ name: String) -> Data? {
        guard case let .blob(bytes) = row.value(name), !bytes.isEmpty else { return nil }
        return bytes
    }
}
struct PhotosCatalog {
    let store: PhotosSQLiteStore
    let schema: PhotosSchemaResolver

    init(store: PhotosSQLiteStore) throws {
        self.store = store
        schema = try PhotosSchemaResolver(store)
    }

    var assetJoins: String {
        """
        FROM ZASSET a
        LEFT JOIN ZADDITIONALASSETATTRIBUTES x ON x.Z_PK = a.ZADDITIONALATTRIBUTES
        LEFT JOIN ZASSETDESCRIPTION d ON d.Z_PK = x.ZASSETDESCRIPTION
        """
    }

    var keywords: String {
        """
        FROM Z_1KEYWORDS j JOIN ZKEYWORD k ON k.Z_PK = j.\(schema.keywordColumn)
        WHERE j.Z_1ASSETATTRIBUTES = x.Z_PK AND k.ZTITLE IS NOT NULL
        """
    }

    var assetProjection: String {
        assetProjection(includeKeywords: true)
    }

    func assetProjection(includeKeywords: Bool) -> String {
        let keywordsSQL = includeKeywords
            ? "(SELECT json_group_array(title) FROM (SELECT DISTINCT k.ZTITLE AS title \(keywords) ORDER BY title))"
            : "NULL"
        return """
        SELECT a.ZUUID, a.ZFILENAME, a.ZKIND, a.ZKINDSUBTYPE, \(schema.utiProjection) AS uti,
               \(schema.rawAlternatePredicate) AS hasRawAlternate,
               a.ZWIDTH, a.ZHEIGHT, a.ZORIENTATION, a.ZDURATION, a.ZDATECREATED, a.ZMODIFICATIONDATE,
               a.ZADDEDDATE, a.ZLATITUDE, a.ZLONGITUDE, a.ZFAVORITE, a.ZHIDDEN, a.ZADJUSTMENTSSTATE,
               \(schema.adjustmentTimestampProjection) AS adjustmentTimestamp,
               a.ZAVALANCHEUUID, \(PhotosModelConstants.burstPick) AS isPick, a.ZSPATIALTYPE,
               \(schema.assetScopeProjection) AS assetScope,
               \(PhotosModelConstants.originalFileSize),
               x.ZORIGINALFILENAME, x.ZTITLE, x.ZCAMERACAPTUREDEVICE, x.ZTIMEZONENAME, x.ZTIMEZONEOFFSET,
               d.ZLONGDESCRIPTION, \(schema.ratingProjection) AS rating, a.Z_PK,
               \(keywordsSQL) AS keywords,
               CASE WHEN a.ZAVALANCHEUUID IS NOT NULL THEN
                 (SELECT count(*) FROM ZASSET b WHERE b.ZAVALANCHEUUID = a.ZAVALANCHEUUID AND b.ZTRASHEDSTATE = 0)
               END AS burstCount
        """
    }

    /// Include every user folder in the parent map, even when selecting the albums of just one asset.
    func albums(
        includeHidden: Bool, containing assetKey: Int? = nil, includeParticipants: Bool = false
    ) throws -> [PhotoAlbumSnapshot] {
        let membership = "\(schema.albumTable) j JOIN ZASSET a ON a.Z_PK = j.Z_3ASSETS"
        let visible = includeHidden ? "" : "AND a.ZHIDDEN = 0"
        let count = """
            SELECT count(DISTINCT a.Z_PK) FROM \(membership)
            WHERE j.\(schema.albumColumn) = g.Z_PK AND a.ZTRASHEDSTATE = 0 \(visible)
            """
        let selection = assetKey.map {
            "AND EXISTS (SELECT 1 FROM \(schema.albumTable) j "
                + "WHERE j.\(schema.albumColumn) = g.Z_PK AND j.Z_3ASSETS = \($0))"
        } ?? ""
        let sql = """
            SELECT Z_PK, ZUUID, ZTITLE, ZKIND, ZPARENTFOLDER, ZSTARTDATE, ZENDDATE,
                   CASE WHEN ZKIND = 2 THEN (\(count)) END AS assetCount
            FROM ZGENERICALBUM g
            WHERE ZTRASHEDSTATE = 0 AND (ZKIND = 4000 OR (ZKIND = 2 \(selection)))
            """
        let rows = try store.rows(sql, map: AlbumRow.init)
        var folders: [Int: AlbumRow] = [:]
        for row in rows where row.isFolder {
            guard folders.updateValue(row, forKey: row.key) == nil else {
                throw PhotosSchemaResolver.unsupported("Duplicate folder key.")
            }
        }
        let userAlbums = rows.filter { !$0.isFolder }.map { PhotoAlbumSnapshot(album: $0.album(in: folders)) }
        let sharedAlbums = try PhotosSharedAlbumReader(store: store, schema: schema)
            .albums(includeHidden: includeHidden, containing: assetKey, includeParticipants: includeParticipants)
        return (userAlbums + sharedAlbums).sorted { ($0.album.path, $0.album.id) < ($1.album.path, $1.album.id) }
    }
}

private struct AlbumRow {
    let key: Int
    let uuid: String
    let title: String
    let isFolder: Bool
    let parent: Int?
    let count: Int
    let start: Date?
    let end: Date?

    init(_ row: PhotoSQLRow) throws {
        guard let key = row.integer("Z_PK"), let uuid = row.string("ZUUID") else {
            throw PhotosSchemaResolver.unsupported("Missing Album key or UUID.")
        }
        self.key = key
        self.uuid = uuid
        title = row.string("ZTITLE") ?? ""
        isFolder = row.integer("ZKIND") == 4000
        parent = row.integer("ZPARENTFOLDER")
        count = row.integer("assetCount") ?? 0
        start = row.date("ZSTARTDATE")
        end = row.date("ZENDDATE")
    }

    func album(in folders: [Int: Self]) -> PhotoAlbumInfo {
        var ancestor = parent
        var names: [String] = []
        var visited: Set<Int> = []
        while let key = ancestor, visited.insert(key).inserted, let folder = folders[key] {
            names.append(folder.title)
            ancestor = folder.parent
        }
        return PhotoAlbumInfo(id: uuid.uppercased(), title: title,
                              folderPath: names.isEmpty ? nil : names.reversed().joined(separator: "/"),
                              assetCount: count, startDate: start, endDate: end)
    }
}
