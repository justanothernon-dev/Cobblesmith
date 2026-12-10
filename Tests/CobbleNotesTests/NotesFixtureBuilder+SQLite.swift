import Foundation
import SQLite3

/// Builds synthetic `ICTTAudioRecording` mergeable-data blobs and WAL-mode `NoteStore.sqlite` fixtures.
struct CRDTAudioTranscriptBuilder {
    let words: [SyntheticAudioWord]
    let summary: String?
    private let keys = [
        "fragments", "transcript", "UUIDIndex", "text", "timestamp",
        "duration", "speaker", "self", "doubleValue", "summary"
    ]
    private let types = [
        "com.apple.CRDT.NSUUID",
        "com.apple.notes.ICTTAudioRecording",
        "com.apple.notes.ICTTAudioRecording.Fragment",
        "com.apple.notes.ICTTTranscriptSegment",
        "com.apple.CRDT.NSString",
        "com.apple.CRDT.NSNumber"
    ]
    private var uuids: [[UInt8]] = []
    private var entries: [NotesProtoEncoder] = []

    init(words: [SyntheticAudioWord], summary: String?) {
        self.words = words
        self.summary = summary
    }

    private mutating func addUUID() -> Int {
        uuids.append(withUnsafeBytes(of: UUID().uuid) { Array($0) })
        return uuids.count - 1
    }

    private mutating func addEntry(_ entry: NotesProtoEncoder) -> Int {
        entries.append(entry)
        return entries.count - 1
    }

    private func objectID(_ idx: Int) -> NotesProtoEncoder {
        var obj = NotesProtoEncoder()
        obj.int(6, idx)
        return obj
    }

    private mutating func wrapRegister(_ targetIdx: Int) -> Int {
        var reg = NotesProtoEncoder()
        reg.message(2, objectID(targetIdx))
        var entry = NotesProtoEncoder()
        entry.message(1, reg)
        return addEntry(entry)
    }

    private mutating func stringRegister(_ text: String) -> Int {
        var val = NotesProtoEncoder()
        val.string(4, text)
        var item = NotesProtoEncoder()
        item.int(1, 7) // "self"
        item.message(2, val)
        var map = NotesProtoEncoder()
        map.int(1, 4) // NSString
        map.message(3, item)
        var obj = NotesProtoEncoder()
        obj.message(13, map)
        return wrapRegister(addEntry(obj))
    }

    private mutating func doubleRegister(_ num: Double) -> Int {
        var val = NotesProtoEncoder()
        val.fixed64Double(3, num)
        var item = NotesProtoEncoder()
        item.int(1, 8) // "doubleValue"
        item.message(2, val)
        var map = NotesProtoEncoder()
        map.int(1, 5) // NSNumber
        map.message(3, item)
        var obj = NotesProtoEncoder()
        obj.message(13, map)
        return wrapRegister(addEntry(obj))
    }

    private mutating func uuidKeyObject(_ slot: Int) -> Int {
        var val = NotesProtoEncoder()
        val.int(2, slot)
        var item = NotesProtoEncoder()
        item.int(1, 2) // "UUIDIndex"
        item.message(2, val)
        var map = NotesProtoEncoder()
        map.int(1, 0) // NSUUID
        map.message(3, item)
        var obj = NotesProtoEncoder()
        obj.message(13, map)
        return addEntry(obj)
    }

    private mutating func buildSegmentsSetEntry() -> Int {
        var ordering = NotesProtoEncoder()
        var dict = NotesProtoEncoder()
        for (pos, word) in words.enumerated() {
            let slot = addUUID()
            var pair = NotesProtoEncoder()
            pair.int(1, pos)
            pair.rawBytes(2, uuids[slot])
            ordering.message(2, pair)

            var segMap = NotesProtoEncoder()
            segMap.int(1, 3) // ICTTTranscriptSegment
            var pairs: [(Int, Int)] = [
                (3, stringRegister(word.text)),
                (4, doubleRegister(word.start)),
                (5, doubleRegister(word.duration))
            ]
            if let spk = word.speaker { pairs.append((6, stringRegister(spk))) }
            for (kIdx, target) in pairs {
                var field = NotesProtoEncoder()
                field.int(1, kIdx)
                field.message(2, objectID(target))
                segMap.message(3, field)
            }
            var segObj = NotesProtoEncoder()
            segObj.message(13, segMap)
            let segIdx = addEntry(segObj)

            var dictElem = NotesProtoEncoder()
            dictElem.message(1, objectID(uuidKeyObject(slot)))
            dictElem.message(2, objectID(segIdx))
            dict.message(1, dictElem)
        }
        var set15 = NotesProtoEncoder()
        set15.message(1, ordering)
        set15.message(2, dict)
        var setObj = NotesProtoEncoder()
        setObj.message(15, set15)
        return addEntry(setObj)
    }

    mutating func build() -> [UInt8] {
        let setIdx = buildSegmentsSetEntry()

        var fragMap = NotesProtoEncoder()
        fragMap.int(1, 2) // Fragment
        var trField = NotesProtoEncoder()
        trField.int(1, 1) // "transcript"
        trField.message(2, objectID(setIdx))
        fragMap.message(3, trField)
        var fragObj = NotesProtoEncoder()
        fragObj.message(13, fragMap)
        let fragIdx = addEntry(fragObj)

        var listItem = NotesProtoEncoder()
        listItem.message(2, objectID(fragIdx))
        var list5 = NotesProtoEncoder()
        list5.message(1, listItem)
        var listObj = NotesProtoEncoder()
        listObj.message(5, list5)
        let listIdx = addEntry(listObj)

        var recMap = NotesProtoEncoder()
        recMap.int(1, 1) // ICTTAudioRecording
        var fragsField = NotesProtoEncoder()
        fragsField.int(1, 0) // "fragments"
        fragsField.message(2, objectID(listIdx))
        recMap.message(3, fragsField)
        if let summary {
            var noteObj = NotesProtoEncoder()
            noteObj.message(10, NotesProtobufFixtures.encodeNoteMessage([SyntheticNoteRun(text: summary)]))
            let sumReg = wrapRegister(addEntry(noteObj))
            var sumField = NotesProtoEncoder()
            sumField.int(1, 9) // "summary"
            sumField.message(2, objectID(sumReg))
            recMap.message(3, sumField)
        }
        var recObj = NotesProtoEncoder()
        recObj.message(13, recMap)
        _ = addEntry(recObj)

        var root = NotesProtoEncoder()
        for entry in entries { root.message(3, entry) }
        for keyName in keys { root.string(4, keyName) }
        for typeName in types { root.string(5, typeName) }
        for uuid in uuids { root.rawBytes(6, uuid) }
        return root.bytes
    }
}

/// Synthetic WAL-mode `NoteStore.sqlite` database builder encoding live macOS 27 Core Data columns.
final class SyntheticNotesSQLiteStore {
    static let storeUUID = "A0000000-0000-4000-8000-000000000001"
    let rootURL: URL
    let sqliteURL: URL
    private var database: OpaquePointer?

    init(rootURL: URL, walMode: Bool = true, createSchema: Bool = true) throws {
        self.rootURL = rootURL
        self.sqliteURL = rootURL.appendingPathComponent("NoteStore.sqlite")
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(sqliteURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw NSError(domain: "SyntheticNotesSQLite", code: 1)
        }
        self.database = handle
        if walMode {
            try exec("PRAGMA journal_mode = WAL;")
            try exec("PRAGMA wal_autocheckpoint = 0;")
        }
        if createSchema {
            try createMacOS27Schema()
        } else {
            _ = try? exec("SELECT COUNT(*) FROM Z_METADATA;")
        }
    }

    static func reopenExistingWAL(rootURL: URL) throws -> SyntheticNotesSQLiteStore {
        try SyntheticNotesSQLiteStore(rootURL: rootURL, walMode: true, createSchema: false)
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    func closeCleanlyCheckpointingWAL() {
        guard let database else { return }
        _ = sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
        sqlite3_close(database)
        self.database = nil
    }

    func exec(_ sql: String) throws {
        guard let database else { throw NSError(domain: "SyntheticNotesSQLite", code: 2) }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(database, sql, nil, nil, &errMsg) != SQLITE_OK {
            let text = errMsg.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errMsg)
            throw NSError(domain: "SyntheticNotesSQLite", code: 3, userInfo: [NSLocalizedDescriptionKey: text])
        }
    }

    func bindInsert(_ sql: String, bindings: [Any?]) throws {
        guard let database else { throw NSError(domain: "SyntheticNotesSQLite", code: 4) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            let msg = String(cString: sqlite3_errmsg(database))
            throw NSError(domain: "SyntheticNotesSQLite", code: 5, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (idx, value) in bindings.enumerated() {
            let col = Int32(idx + 1)
            switch value {
            case nil:
                sqlite3_bind_null(stmt, col)
            case let intVal as Int:
                sqlite3_bind_int64(stmt, col, sqlite3_int64(intVal))
            case let dblVal as Double:
                sqlite3_bind_double(stmt, col, dblVal)
            case let strVal as String:
                sqlite3_bind_text(stmt, col, strVal, -1, transient)
            case let dataVal as Data:
                dataVal.withUnsafeBytes { raw in
                    _ = sqlite3_bind_blob(stmt, col, raw.baseAddress, Int32(dataVal.count), transient)
                }
            default:
                sqlite3_bind_null(stmt, col)
            }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(database))
            throw NSError(domain: "SyntheticNotesSQLite", code: 6, userInfo: [NSLocalizedDescriptionKey: msg])
        }
    }

    private func createMacOS27Schema() throws {
        try exec("""
        CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB);
        INSERT INTO Z_METADATA (Z_VERSION, Z_UUID) VALUES (1, '\(Self.storeUUID)');
        CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
        INSERT INTO Z_PRIMARYKEY VALUES
            (5, 'ICAttachment', 3, 100),
            (8, 'ICHashtag', 3, 100),
            (9, 'ICInlineAttachment', 3, 100),
            (11, 'ICMedia', 3, 100),
            (12, 'ICNote', 3, 100),
            (14, 'ICAccount', 13, 100),
            (15, 'ICFolder', 13, 100),
            (19, 'ICNoteData', 0, 100);
        CREATE TABLE ZICNOTEDATA (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZNOTE INTEGER,
            ZCRYPTOINITIALIZATIONVECTOR BLOB, ZCRYPTOTAG BLOB, ZDATA BLOB
        );
        CREATE TABLE ZICCLOUDSYNCINGOBJECT (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZIDENTIFIER VARCHAR, ZMARKEDFORDELETION INTEGER DEFAULT 0,
            ZISPASSWORDPROTECTED INTEGER DEFAULT 0, ZISPINNED INTEGER DEFAULT 0,
            ZACCOUNTTYPE INTEGER, ZNAME VARCHAR,
            ZFOLDERTYPE INTEGER DEFAULT 0, ZTITLE2 VARCHAR, ZPARENT INTEGER, ZACCOUNT8 INTEGER,
            ZSMARTFOLDERQUERYJSON VARCHAR,
            ZACCOUNT7 INTEGER, ZACCOUNT3 INTEGER, ZFOLDER INTEGER, ZNOTEDATA INTEGER,
            ZTITLE1 VARCHAR, ZSNIPPET VARCHAR, ZCREATIONDATE3 FLOAT, ZMODIFICATIONDATE1 FLOAT,
            ZSERVERSHAREDATA BLOB, ZLEGACYNOTEHTMLSTRING VARCHAR,
            ZACCOUNT1 INTEGER, ZNOTE INTEGER, ZMEDIA INTEGER, ZPARENTATTACHMENT INTEGER,
            ZTYPEUTI VARCHAR, ZTITLE VARCHAR, ZURLSTRING VARCHAR,
            ZOCRSUMMARY VARCHAR, ZHANDWRITINGSUMMARY VARCHAR, ZMERGEABLEDATA1 BLOB,
            ZCREATIONDATE FLOAT, ZMODIFICATIONDATE FLOAT,
            ZACCOUNT6 INTEGER, ZFILENAME VARCHAR, ZGENERATION1 VARCHAR,
            ZACCOUNT4 INTEGER, ZNOTE1 INTEGER, ZTYPEUTI1 VARCHAR,
            ZALTTEXT VARCHAR, ZTOKENCONTENTIDENTIFIER VARCHAR
        );
        """)
    }
}
