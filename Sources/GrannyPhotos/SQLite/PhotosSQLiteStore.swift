// Copyright 2025 Tijs Teulings
// SPDX-License-Identifier: Apache-2.0
// Adapted from LadderKit's PhotosDatabase.swift.
// Modified for GrannySwift: read-only transactions, typed errors and schema-validated relationships.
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

import Darwin
import Foundation
import GrannyCore
import SQLite3

/// Each operation owns its connection and reads one consistent view of the main file and WAL.
struct PhotosSQLiteStore {
    private let handle: OpaquePointer

    static func read<T>(library: URL, _ body: (Self) throws -> T) throws -> T {
        let path = library.appendingPathComponent("database/Photos.sqlite").path
        do {
            return try snapshot(path: path, body)
        } catch let error as GrannyError where error.code == "photos_database_busy" {
            Thread.sleep(forTimeInterval: 0.05)
            return try snapshot(path: path, body)
        }
    }

    static func snapshot<T>(path: String, _ body: (Self) throws -> T) throws -> T {
        guard access(path, R_OK) == 0 else {
            let reason = errno
            if reason == EACCES || reason == EPERM { throw permissionError }
            if reason == ENOENT || reason == ENOTDIR {
                throw GrannyError(code: "not_found", message: "Photo Library database not found.", exitCode: .notFound)
            }
            throw GrannyError(code: "photos_database_unavailable", message: "Cannot access the Photo Library database.",
                              exitCode: .runtimeOrUncertainFailure)
        }
        var database: OpaquePointer?
        let result = sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(database) }
        guard result == SQLITE_OK, let database else { throw failure(result, database) }
        guard sqlite3_db_readonly(database, "main") == 1 else {
            throw GrannyError(code: "photos_database_not_readonly", message: "A read-only connection is required.",
                              exitCode: .permissionOrGuardBlocked)
        }
        let store = Self(handle: database)
        try store.check(sqlite3_busy_timeout(database, 100))
        try store.check(sqlite3_exec(database, "PRAGMA query_only = ON; BEGIN DEFERRED;", nil, nil, nil))
        let value = try body(store)
        try store.check(sqlite3_exec(database, "COMMIT", nil, nil, nil))
        return value
    }

    func rows<T>(_ sql: String, _ bindings: [String] = [], map: (PhotoSQLRow) throws -> T) throws -> [T] {
        var values: [T] = []
        try forEachRow(sql, bindings) { values.append(try map($0)) }
        return values
    }

    func columns(in table: String) throws -> Set<String> {
        Set(try rows("SELECT name FROM pragma_table_xinfo(?)", [table]) { $0.string("name") }.compactMap { $0 })
    }

    func forEachRow(_ sql: String, _ bindings: [String] = [], _ visit: (PhotoSQLRow) throws -> Void) throws {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        defer { sqlite3_finalize(statement) }
        guard let statement else { throw Self.failure(SQLITE_ERROR, handle) }
        for (index, value) in bindings.enumerated() {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            try check(sqlite3_bind_text(statement, Int32(index + 1), value, Int32(value.utf8.count), transient))
        }
        let row = PhotoSQLRow(statement)
        while true {
            let status = sqlite3_step(statement)
            switch status {
            case SQLITE_ROW: try visit(row)
            case SQLITE_DONE: return
            default: throw Self.failure(status, handle)
            }
        }
    }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else { throw Self.failure(code, handle) }
    }

    private static var permissionError: GrannyError {
        GrannyError(code: "permission_denied", message: "Cannot read the Photo Library database.",
                    exitCode: .permissionOrGuardBlocked, missingPermission: "full_disk_access",
                    remediation: "Enable Full Disk Access for the app running granny.")
    }

    private static func failure(_ code: Int32, _ database: OpaquePointer?) -> GrannyError {
        let systemError = database.map(sqlite3_system_errno)
        if systemError == EACCES || systemError == EPERM || code == SQLITE_PERM || code == SQLITE_AUTH {
            return permissionError
        }
        if code == SQLITE_BUSY {
            return GrannyError(code: "photos_database_busy", message: "The Photo Library database is busy.",
                              exitCode: .runtimeOrUncertainFailure)
        }
        return GrannyError(code: "photos_database_error", message: "Could not read the Photo Library (SQLite \(code)).",
                          exitCode: .runtimeOrUncertainFailure)
    }
}

/// Column names are resolved once at prepare time. Values are copied before stepping again.
struct PhotoSQLRow {
    private let statement: OpaquePointer
    private let columns: [String: Int32]

    init(_ statement: OpaquePointer) {
        self.statement = statement
        columns = Dictionary(uniqueKeysWithValues: (0..<sqlite3_column_count(statement)).map {
            (String(cString: sqlite3_column_name(statement, $0)), $0)
        })
    }

    func string(_ name: String) -> String? {
        guard let index = columns[name], let value = sqlite3_column_text(statement, index) else { return nil }
        return String(bytes: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index))),
                      encoding: .utf8)
    }

    func integer(_ name: String) -> Int? {
        integer64(name).map(Int.init)
    }

    func integer64(_ name: String) -> Int64? {
        guard let index = columns[name], sqlite3_column_type(statement, index) == SQLITE_INTEGER else { return nil }
        return sqlite3_column_int64(statement, index)
    }

    func number(_ name: String) -> Double? {
        guard let index = columns[name], sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(statement, index)
    }

    func date(_ name: String) -> Date? {
        number(name).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    func blob(_ name: String) -> Data? {
        guard let index = columns[name], let bytes = sqlite3_column_blob(statement, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, index)))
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
        """
        SELECT a.ZUUID, a.ZFILENAME, a.ZKIND, a.ZKINDSUBTYPE, \(schema.utiProjection) AS uti,
               \(schema.rawAlternatePredicate) AS hasRawAlternate,
               a.ZWIDTH, a.ZHEIGHT, a.ZORIENTATION, a.ZDURATION, a.ZDATECREATED, a.ZMODIFICATIONDATE,
               a.ZADDEDDATE, a.ZLATITUDE, a.ZLONGITUDE, a.ZFAVORITE, a.ZHIDDEN, a.ZADJUSTMENTSSTATE,
               a.ZAVALANCHEUUID, \(PhotosModelConstants.burstPick) AS isPick, a.ZSPATIALTYPE,
               \(schema.bundleScopeProjection) AS ZBUNDLESCOPE, \(schema.savedAssetTypeProjection) AS ZSAVEDASSETTYPE,
               \(schema.collectionShareProjection) AS ZCOLLECTIONSHARE,
               \(schema.assetScopeProjection) AS assetScope,
               \(PhotosModelConstants.originalFileSize),
               x.ZORIGINALFILENAME, x.ZTITLE, x.ZCAMERACAPTUREDEVICE, x.ZTIMEZONENAME, x.ZTIMEZONEOFFSET,
               d.ZLONGDESCRIPTION, \(schema.ratingProjection) AS rating, a.Z_PK,
               (SELECT json_group_array(title) FROM (SELECT DISTINCT k.ZTITLE AS title \(keywords) ORDER BY title))
                 AS keywords,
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
