import CobblePhone
import Darwin
import Foundation
import SmithCore
import SmithTestSupport
import SQLite3
import Testing

struct SyntheticVoicemailSpec: Sendable {
    var uuidString: String? = UUID().uuidString
    var rawUUIDBlob: Data?
    var sender: String = "+14155550101"
    var recipient: String? = "+14155550100"
    var dateCreated: Date
    var dateModified: Date?
    var dateDeleted: Date?
    var duration: Double = 18.0
    var isRead: Int = 0
    var mailboxType: Int = 0
    var mailboxTypeV2: Int? = -1
    var provider: String? = "com.apple.coretelephony"
    var messageType: Int? = 1
    var fileType: String? = "amr"
    var transcriptionStatus: Int? = 4
    var transcriptType: String? = "transcript"
    var callUUIDString: String?
    var transcriptBlob: Data?
    var transcriptDataBlob: Data?
    var audioBytes: Data?
}

enum VoicemailArchiveFixtures {
    static func carrierArchive(
        text: String,
        confidence: Double = 0.94,
        segments: [(String, Double)] = []
    ) throws -> Data {
        let resolvedSegments = segments.isEmpty ? [(text, confidence)] : segments
        let nsSegments: [NSDictionary] = resolvedSegments.map { segmentText, segConfidence in
            [
                "substring": segmentText,
                "confidence": segConfidence,
                "timestamp": 0.0,
                "duration": 1.0
            ]
        }
        let root: NSDictionary = [
            "transcriptionString": text,
            "confidence": confidence,
            "segments": nsSegments as NSArray
        ]
        return try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)
    }

    static func faceTimeCaptionArrayArchive(segments: [(String, Double)]) throws -> Data {
        let items: [NSDictionary] = segments.map { segmentText, segConfidence in
            [
                "text": segmentText,
                "confidence": segConfidence,
                "utteranceDuration": 1.25
            ]
        }
        return try NSKeyedArchiver.archivedData(withRootObject: items as NSArray, requiringSecureCoding: false)
    }

    static func cyclicArchive() throws -> Data {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>$archiver</key><string>NSKeyedArchiver</string>
            <key>$objects</key>
            <array>
                <string>$null</string>
                <dict><key>segments</key><dict><key>CF$UID</key><integer>2</integer></dict></dict>
                <dict><key>loop</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            </array>
            <key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            <key>$version</key><integer>100000</integer>
        </dict>
        </plist>
        """
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil)
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    static func deepArchive(levels: Int = 40) throws -> Data {
        var entries = ["<string>$null</string>"]
        for index in 1..<levels {
            entries.append(
                "<dict><key>next</key><dict><key>CF$UID</key><integer>\(index + 1)</integer></dict></dict>"
            )
        }
        entries.append("<dict><key>transcriptionString</key><string>deep</string></dict>")
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>$archiver</key><string>NSKeyedArchiver</string>
            <key>$objects</key><array>\(entries.joined(separator: "\n"))</array>
            <key>$top</key><dict><key>root</key><dict><key>CF$UID</key><integer>1</integer></dict></dict>
            <key>$version</key><integer>100000</integer>
        </dict>
        </plist>
        """
        let plist = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil)
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    static func uuidData(_ string: String) throws -> Data {
        let parsed = try #require(UUID(uuidString: string))
        return withUnsafeBytes(of: parsed.uuid) { Data($0) }
    }
}

final class VoicemailFixtureBuilder: @unchecked Sendable {
    let homeURL: URL
    let dataStoreURL: URL
    let databaseURL: URL
    let assetsURL: URL
    private var writer: OpaquePointer?

    init(
        prefix: String = "cbl-vm",
        simulateFullDiskAccessGranted: Bool = true,
        includeMailboxColumns: Bool = true,
        includeProviderAndTypeColumns: Bool = true,
        includeRequiredFromColumn: Bool = true
    ) throws {
        homeURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        dataStoreURL = VoicemailStorePaths.defaultDataStoreURL(homeDirectoryURL: homeURL)
        databaseURL = VoicemailStorePaths.databaseURL(in: dataStoreURL)
        assetsURL = VoicemailStorePaths.assetsDirectoryURL(in: dataStoreURL)

        try FileManager.default.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: homeURL.appendingPathComponent(".config/cobble", isDirectory: true),
            withIntermediateDirectories: true
        )
        if simulateFullDiskAccessGranted {
            let messagesDir = homeURL.appendingPathComponent("Library/Messages", isDirectory: true)
            try FileManager.default.createDirectory(at: messagesDir, withIntermediateDirectories: true)
            try Data().write(to: messagesDir.appendingPathComponent("chat.db"))
        }
        // Also initialize an empty CallHistory.storedata when testing cross-domain CLI Scope Tokens.
        try createCompanionCallsDatabase()

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw NSError(domain: "VoicemailFixtureBuilder", code: 1)
        }
        writer = handle
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA wal_autocheckpoint = 0;")
        try createSchema(
            includeMailbox: includeMailboxColumns,
            includeProviderAndType: includeProviderAndTypeColumns,
            includeFrom: includeRequiredFromColumn
        )
    }

    private func createCompanionCallsDatabase() throws {
        let callsURL = CallsStorePaths.defaultDatabaseURL(homeDirectoryURL: homeURL)
        try FileManager.default.createDirectory(
            at: callsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(callsURL.path, &handle, flags, nil) == SQLITE_OK, let handle else { return }
        defer { sqlite3_close(handle) }
        _ = sqlite3_exec(handle, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        let ddl = "CREATE TABLE ZCALLRECORD (Z_PK INTEGER PRIMARY KEY, ZUNIQUE_ID VARCHAR, ZDATE TIMESTAMP, "
            + "ZDURATION FLOAT, ZORIGINATED INTEGER, ZANSWERED INTEGER, ZADDRESS VARCHAR, ZSERVICE_PROVIDER VARCHAR);"
        _ = sqlite3_exec(handle, ddl, nil, nil, nil)
        _ = sqlite3_exec(
            handle,
            "CREATE TABLE ZHANDLE (Z_PK INTEGER PRIMARY KEY, ZTYPE INTEGER, ZNORMALIZEDVALUE VARCHAR, ZVALUE VARCHAR);",
            nil, nil, nil
        )
    }

    private func createSchema(includeMailbox: Bool, includeProviderAndType: Bool, includeFrom: Bool) throws {
        var columns = [
            "Z_PK INTEGER PRIMARY KEY AUTOINCREMENT",
            "ZRECORDUUID BLOB",
            "ZDATECREATED TIMESTAMP",
            "ZDATEDELETED TIMESTAMP",
            "ZDATEMODIFIED TIMESTAMP",
            "ZDURATION FLOAT",
            "ZISREAD INTEGER",
            "ZFILETYPE VARCHAR",
            "ZRECIPIENT VARCHAR",
            "ZTRANSCRIPTIONSTATUS INTEGER",
            "ZTRANSCRIPTTYPE VARCHAR",
            "ZCALLUUID BLOB",
            "ZTRANSCRIPT BLOB",
            "ZTRANSCRIPTDATA BLOB"
        ]
        if includeFrom { columns.append("ZFROM VARCHAR") }
        if includeMailbox { columns += ["ZMAILBOXTYPE INTEGER", "ZMAILBOXTYPEV2 INTEGER"] }
        if includeProviderAndType { columns += ["ZPROVIDER VARCHAR", "ZMESSAGETYPE INTEGER"] }
        try execute("CREATE TABLE ZSTOREDMESSAGE (\(columns.joined(separator: ", ")));")
    }

    @discardableResult
    func insertVoicemail(_ spec: SyntheticVoicemailSpec, checkpointAfter: Bool = false) throws -> Int64 {
        let uuidBytes: Data
        if let raw = spec.rawUUIDBlob {
            uuidBytes = raw
        } else {
            uuidBytes = try VoicemailArchiveFixtures.uuidData(spec.uuidString ?? UUID().uuidString)
        }
        let sql = """
        INSERT INTO ZSTOREDMESSAGE (
            ZRECORDUUID, ZFROM, ZRECIPIENT, ZDATECREATED, ZDATEMODIFIED, ZDATEDELETED,
            ZDURATION, ZISREAD, ZMAILBOXTYPE, ZMAILBOXTYPEV2, ZPROVIDER, ZMESSAGETYPE,
            ZFILETYPE, ZTRANSCRIPTIONSTATUS, ZTRANSCRIPTTYPE, ZCALLUUID, ZTRANSCRIPT, ZTRANSCRIPTDATA
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw NSError(domain: "VoicemailFixtureBuilder", code: 2)
        }
        defer { sqlite3_finalize(stmt) }
        try bindVoicemail(stmt, spec: spec, uuidBytes: uuidBytes)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "VoicemailFixtureBuilder", code: 3)
        }
        let rowPK = sqlite3_last_insert_rowid(writer)
        if let audioBytes = spec.audioBytes, let uuidStr = spec.uuidString?.uppercased(), let ext = spec.fileType {
            let prefix = String(uuidStr.prefix(2))
            let dir = assetsURL.appendingPathComponent(prefix, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try audioBytes.write(to: dir.appendingPathComponent("\(uuidStr).\(ext)"))
        }
        if checkpointAfter {
            try execute("PRAGMA wal_checkpoint(TRUNCATE);")
        }
        return rowPK
    }

    private func bindVoicemail(_ stmt: OpaquePointer, spec: SyntheticVoicemailSpec, uuidBytes: Data) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        bindBlob(stmt, index: 1, data: uuidBytes, transient: transient)
        sqlite3_bind_text(stmt, 2, spec.sender, -1, transient)
        bindOptionalText(stmt, index: 3, value: spec.recipient, transient: transient)
        sqlite3_bind_double(stmt, 4, spec.dateCreated.timeIntervalSinceReferenceDate)
        bindOptionalDate(stmt, index: 5, value: spec.dateModified)
        bindOptionalDate(stmt, index: 6, value: spec.dateDeleted)
        sqlite3_bind_double(stmt, 7, spec.duration)
        sqlite3_bind_int(stmt, 8, Int32(spec.isRead))
        sqlite3_bind_int(stmt, 9, Int32(spec.mailboxType))
        bindOptionalInt(stmt, index: 10, value: spec.mailboxTypeV2)
        bindOptionalText(stmt, index: 11, value: spec.provider, transient: transient)
        bindOptionalInt(stmt, index: 12, value: spec.messageType)
        bindOptionalText(stmt, index: 13, value: spec.fileType, transient: transient)
        bindOptionalInt(stmt, index: 14, value: spec.transcriptionStatus)
        bindOptionalText(stmt, index: 15, value: spec.transcriptType, transient: transient)
        if let callUUID = spec.callUUIDString {
            bindBlob(stmt, index: 16, data: try VoicemailArchiveFixtures.uuidData(callUUID), transient: transient)
        } else {
            sqlite3_bind_null(stmt, 16)
        }
        bindBlob(stmt, index: 17, data: spec.transcriptBlob, transient: transient)
        bindBlob(stmt, index: 18, data: spec.transcriptDataBlob, transient: transient)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "VoicemailFixtureBuilder", code: 4)
        }
    }

    func writeScopes(_ entries: [String: (token: String, domains: [String: ScopeDomainRule])]) throws {
        var scopes: [String: ScopeEntry] = [:]
        for (name, value) in entries {
            scopes[name] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(value.token),
                createdAt: "2026-12-06T12:00:00Z",
                domains: value.domains
            )
        }
        try ScopeStore(url: homeURL.appendingPathComponent(".config/cobble/scopes.json"))
            .save(ScopeFileDocument(scopes: scopes))
    }

    func startHost() async throws -> TestPermissionHost {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        env.removeValue(forKey: "COBBLE_APP_BUNDLE")
        env.removeValue(forKey: "COBBLE_SCOPE_TOKEN")
        env["COBBLE_BUILD_COMMIT"] = "voicemail-acceptance-v1"
        return try await TestPermissionHost.start(executable: TestCLI.buildIfMissing(), home: homeURL, environment: env)
    }

    func cleanup() {
        if let writer {
            sqlite3_close(writer)
            self.writer = nil
        }
        try? FileManager.default.removeItem(at: homeURL)
    }

    deinit { cleanup() }
}

private extension VoicemailFixtureBuilder {
    func bindBlob(_ stmt: OpaquePointer, index: Int32, data: Data?, transient: sqlite3_destructor_type) {
        guard let data else {
            sqlite3_bind_null(stmt, index)
            return
        }
        data.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), transient)
        }
    }

    func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?, transient: sqlite3_destructor_type) {
        if let value { sqlite3_bind_text(stmt, index, value, -1, transient) } else { sqlite3_bind_null(stmt, index) }
    }

    func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value { sqlite3_bind_int(stmt, index, Int32(value)) } else { sqlite3_bind_null(stmt, index) }
    }

    func bindOptionalDate(_ stmt: OpaquePointer, index: Int32, value: Date?) {
        if let value {
            sqlite3_bind_double(stmt, index, value.timeIntervalSinceReferenceDate)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }
}
