import CryptoKit
import Foundation
import SQLite3

/// Builds an invented WAL-mode `Container_v1/Stores/Data-*.sqlite` fixture with shifted `Z_PRIMARYKEY`
/// entity IDs and `Files/Account-1/Attachments/` blobs for deterministic read acceptance tests.
enum RemindersSQLiteFixtureBuilder {
    struct FixturePaths {
        let rootDir: URL
        let storesDir: URL
        let validAttachmentPath: String
        fileprivate let writerHolder: OpenWALConnection
    }

    final class OpenWALConnection: @unchecked Sendable {
        var handle: OpaquePointer?
        init(_ handle: OpaquePointer?) { self.handle = handle }
        deinit {
            if let handle { sqlite3_close_v2(handle) }
        }
    }

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // Non-default Core Data entity IDs to prove dynamic Z_PRIMARYKEY resolution.
    static let entList: Int64 = 103
    static let entSmartList: Int64 = 104
    static let entAccount: Int64 = 110
    static let entAlarm: Int64 = 116
    static let entAssignment: Int64 = 122
    static let entHashtag: Int64 = 128
    static let entRecurrence: Int64 = 135
    static let entSharee: Int64 = 137
    static let entURLAttachment: Int64 = 141
    static let entImageAttachment: Int64 = 142

    static func build() throws -> FixturePaths {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-rem-sqlite-\(UUID().uuidString)", isDirectory: true)
        let container = root.appendingPathComponent("Container_v1", isDirectory: true)
        let stores = container.appendingPathComponent("Stores", isDirectory: true)
        let attachDir = container.appendingPathComponent("Files/Account-1/Attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: stores, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)

        let hashes = try writeAttachmentFiles(in: attachDir)
        let dbURL = stores.appendingPathComponent("Data-account1.sqlite")
        var rawHandle: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(dbURL.path, &rawHandle, openFlags, nil) == SQLITE_OK, let handle = rawHandle else {
            throw NSError(domain: "Fixture", code: 1)
        }

        exec(handle, "PRAGMA journal_mode = WAL; PRAGMA wal_autocheckpoint = 0;")
        createBaseSchema(handle)
        createExtendedSchema(handle)
        seedEntitiesAndLists(handle)
        seedSmartListsAndSharees(handle)
        seedPrimaryReminders(
            handle, validSHA: hashes.validSHA, tamperedSHA: hashes.tamperedSHA, oversizedSHA: hashes.oversizedSHA
        )
        seedBacklogAndTemplates(handle)

        return FixturePaths(
            rootDir: root,
            storesDir: stores,
            validAttachmentPath: hashes.validPath,
            writerHolder: OpenWALConnection(handle)
        )
    }

    private struct AttachmentDigests {
        let validPath: String
        let validSHA: String
        let tamperedSHA: String
        let oversizedSHA: String
    }

    private static func writeAttachmentFiles(in attachDir: URL) throws -> AttachmentDigests {
        let validBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03, 0x04])
        let validSHA = SHA512.hash(data: validBytes).map { String(format: "%02x", $0) }.joined()
        let validFile = attachDir.appendingPathComponent("\(validSHA).png")
        try validBytes.write(to: validFile)

        let tamperedSHA = String(repeating: "ab", count: 64)
        try Data("corrupted-bytes".utf8).write(to: attachDir.appendingPathComponent("\(tamperedSHA).png"))

        let oversizedData = Data(repeating: 0x42, count: 16 * 1024 * 1024 + 64)
        let oversizedSHA = SHA512.hash(data: oversizedData).map { String(format: "%02x", $0) }.joined()
        try oversizedData.write(to: attachDir.appendingPathComponent("\(oversizedSHA).png"))
        return AttachmentDigests(
            validPath: validFile.path, validSHA: validSHA, tamperedSHA: tamperedSHA, oversizedSHA: oversizedSHA
        )
    }

    static func seed(_ fixture: FixturePaths, _ sql: String) throws {
        var connection: OpaquePointer?
        let store = fixture.storesDir.appendingPathComponent("Data-account1.sqlite")
        let status = sqlite3_open_v2(store.path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        guard status == SQLITE_OK, let connection else {
            throw NSError(domain: "RemindersSQLiteFixtureBuilder", code: Int(status))
        }
        exec(connection, sql)
    }

    static func exec(_ handle: OpaquePointer, _ sql: String) {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &errMsg) != SQLITE_OK, let errMsg {
            let text = String(cString: errMsg)
            sqlite3_free(errMsg)
            preconditionFailure("Fixture SQL failed: \(text)")
        }
    }

    static func bindExec(_ handle: OpaquePointer, _ sql: String, blobs: [(Int32, Data)]) {
        if blobs.isEmpty {
            exec(handle, sql)
            return
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            preconditionFailure("Prepare failed: \(String(cString: sqlite3_errmsg(handle)))")
        }
        defer { sqlite3_finalize(stmt) }
        for (idx, data) in blobs {
            data.withUnsafeBytes { rawBuffer in
                _ = sqlite3_bind_blob(stmt, idx, rawBuffer.baseAddress, Int32(data.count), sqliteTransient)
            }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            preconditionFailure("Step failed: \(String(cString: sqlite3_errmsg(handle)))")
        }
    }

    private static func createBaseSchema(_ handle: OpaquePointer) {
        exec(handle, """
        CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
        CREATE TABLE ZREMCDBASELIST (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZACCOUNT INTEGER, ZNAME VARCHAR, ZCKIDENTIFIER VARCHAR, ZISGROUP INTEGER DEFAULT 0,
            ZPARENTLIST INTEGER, ZCOLOR VARCHAR, ZBADGEEMBLEM VARCHAR,
            ZISPINNEDBYCURRENTUSER INTEGER DEFAULT 0, ZPINNEDDATE TIMESTAMP,
            ZSHARINGSTATUS INTEGER DEFAULT 0, ZSMARTLISTTYPE VARCHAR, ZFILTERDATA BLOB,
            ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA BLOB,
            ZREMINDERIDSMERGEABLEORDERING_V2_JSON BLOB
        );
        CREATE TABLE ZREMCDBASESECTION (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZLIST INTEGER, ZTEMPLATE INTEGER, ZCKIDENTIFIER VARCHAR,
            ZDISPLAYNAME VARCHAR, ZCREATIONDATE TIMESTAMP
        );
        CREATE TABLE ZREMCDREMINDER (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZACCOUNT INTEGER, ZLIST INTEGER, ZCKIDENTIFIER VARCHAR,
            ZDACALENDARITEMUNIQUEIDENTIFIER VARCHAR, ZTITLE VARCHAR, ZNOTES VARCHAR,
            ZCOMPLETED INTEGER DEFAULT 0, ZCOMPLETIONDATE TIMESTAMP, ZPRIORITY INTEGER DEFAULT 0,
            ZFLAGGED INTEGER DEFAULT 0, ZISURGENTSTATEENABLEDFORCURRENTUSER INTEGER DEFAULT 0,
            ZDUEDATE TIMESTAMP, ZDISPLAYDATEDATE TIMESTAMP, ZALLDAY INTEGER DEFAULT 0,
            ZSTARTDATE TIMESTAMP, ZCREATIONDATE TIMESTAMP, ZPARENTREMINDER INTEGER,
            ZICSURL VARCHAR, ZDUEDATEDELTAALERTSDATA BLOB
        );
        """)
    }

    private static func createExtendedSchema(_ handle: OpaquePointer) {
        exec(handle, """
        CREATE TABLE ZREMCDHASHTAGLABEL (Z_PK INTEGER PRIMARY KEY, ZNAME VARCHAR);
        CREATE TABLE ZREMCDOBJECT (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZNAME VARCHAR, ZCKIDENTIFIER VARCHAR, ZLIST INTEGER,
            ZREMINDER INTEGER, ZREMINDER1 INTEGER, ZREMINDER2 INTEGER, ZREMINDER3 INTEGER, ZREMINDER4 INTEGER,
            ZHASHTAGLABEL INTEGER, ZURL VARCHAR, ZFILENAME VARCHAR, ZUTI VARCHAR,
            ZFILESIZE INTEGER, ZWIDTH INTEGER, ZHEIGHT INTEGER, ZSHA512SUM VARCHAR,
            ZFREQUENCY INTEGER, ZINTERVAL INTEGER, ZOCCURRENCECOUNT INTEGER, ZENDDATE TIMESTAMP,
            ZDAYSOFTHEWEEK BLOB, ZDAYSOFTHEMONTH BLOB, ZMONTHSOFTHEYEAR BLOB,
            ZDAYSOFTHEYEAR BLOB, ZWEEKSOFTHEYEAR BLOB, ZSETPOSITIONS BLOB,
            ZDISPLAYNAME VARCHAR, ZFIRSTNAME VARCHAR, ZLASTNAME VARCHAR, ZADDRESS1 VARCHAR,
            ZSTATUS INTEGER, ZACCESSLEVEL INTEGER, ZASSIGNEE INTEGER, ZORIGINATOR INTEGER,
            ZASSIGNEDDATE TIMESTAMP, ZCKASSIGNEEIDENTIFIER VARCHAR, ZCKORIGINATORIDENTIFIER VARCHAR
        );
        CREATE TABLE ZREMCDTEMPLATE (
            Z_PK INTEGER PRIMARY KEY, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZNAME VARCHAR, ZCKIDENTIFIER VARCHAR, ZCOLOR VARCHAR, ZBADGEEMBLEM VARCHAR,
            ZCREATIONDATE TIMESTAMP, ZLASTMODIFIEDDATE TIMESTAMP,
            ZPUBLICLINKCREATIONDATE TIMESTAMP, ZPUBLICLINKEXPIRATIONDATE TIMESTAMP,
            ZPUBLICLINKLASTMODIFIEDDATE TIMESTAMP
        );
        CREATE TABLE ZREMCDSAVEDREMINDER (
            Z_PK INTEGER PRIMARY KEY, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZTEMPLATE INTEGER, ZTITLE VARCHAR, ZCKIDENTIFIER VARCHAR,
            ZPARENTSAVEDREMINDERIDENTIFIER VARCHAR, ZPRIORITY INTEGER DEFAULT 0,
            ZDISPLAYDATEISALLDAY INTEGER DEFAULT 0, ZDISPLAYDATEDATE TIMESTAMP, ZCREATIONDATE TIMESTAMP
        );
        """)
    }
}
