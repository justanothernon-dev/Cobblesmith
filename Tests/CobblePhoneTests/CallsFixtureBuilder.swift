import CobblePhone
import Darwin
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import SQLite3
import Testing

struct SyntheticCallSpec: Sendable {
    var uniqueID: String?
    var date: Date
    var duration: Double = 0
    var originated: Int = 0
    var answered: Int = 0
    var read: Int = 1
    var hasMessage: Int = 0
    var callType: Int = 1
    var callCategory: Int = 1
    var serviceProvider: String = "com.apple.Telephony"
    var address: String?
    var storeAddressAsBlob: Bool = false
    var name: String?
    var isoCountryCode: String? = "us"
    var location: String?
    var originatingDeviceName: String?
    var junkConfidence: Int?
    var filteredOutReason: Int?
    var blockedByExtensionName: String?
    var disconnectedCause: Int?
    var remoteHandles: [(value: String, normalized: String?)] = []
}

final class CallsFixtureBuilder: @unchecked Sendable {
    let homeURL: URL
    let databaseURL: URL
    let joinTableName: String
    let joinCallColumn: String
    let joinHandleColumn: String
    private var writer: OpaquePointer?
    private var handleIDs: [String: Int64] = [:]

    init(
        prefix: String = "cbl-calls",
        simulateFullDiskAccessGranted: Bool = true,
        joinTableName: String = "Z_2REMOTEPARTICIPANTHANDLES",
        joinCallColumn: String = "Z_2REMOTEPARTICIPANTCALLS",
        joinHandleColumn: String = "Z_4REMOTEPARTICIPANTHANDLES",
        includeOptionalColumns: Bool = true,
        includeServiceProviderColumn: Bool = true
    ) throws {
        homeURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        databaseURL = CallsStorePaths.defaultDatabaseURL(homeDirectoryURL: homeURL)
        self.joinTableName = joinTableName
        self.joinCallColumn = joinCallColumn
        self.joinHandleColumn = joinHandleColumn

        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: homeURL.appendingPathComponent(".config/cobble", isDirectory: true),
            withIntermediateDirectories: true
        )
        if simulateFullDiskAccessGranted {
            let messagesDir = homeURL.appendingPathComponent("Library/Messages", isDirectory: true)
            try FileManager.default.createDirectory(at: messagesDir, withIntermediateDirectories: true)
            try Data().write(to: messagesDir.appendingPathComponent("chat.db"))
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw NSError(domain: "CallsFixtureBuilder", code: 1)
        }
        writer = handle
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA wal_autocheckpoint = 0;")
        try createSchema(
            includeOptional: includeOptionalColumns,
            includeServiceProvider: includeServiceProviderColumn
        )
    }

    private func createSchema(includeOptional: Bool, includeServiceProvider: Bool) throws {
        var columns = [
            "Z_PK INTEGER PRIMARY KEY AUTOINCREMENT",
            "ZUNIQUE_ID VARCHAR",
            "ZDATE TIMESTAMP",
            "ZDURATION FLOAT",
            "ZORIGINATED INTEGER",
            "ZANSWERED INTEGER",
            "ZADDRESS VARCHAR"
        ]
        if includeServiceProvider {
            columns.append("ZSERVICE_PROVIDER VARCHAR")
        }
        if includeOptional {
            columns += [
                "ZREAD INTEGER", "ZHASMESSAGE INTEGER", "ZCALLTYPE INTEGER", "ZCALL_CATEGORY INTEGER",
                "ZNAME VARCHAR", "ZISO_COUNTRY_CODE VARCHAR", "ZLOCATION VARCHAR",
                "ZORIGINATINGDEVICENAME VARCHAR", "ZJUNKCONFIDENCE INTEGER",
                "ZFILTERED_OUT_REASON INTEGER", "ZBLOCKEDBYEXTENSIONNAME VARCHAR",
                "ZDISCONNECTED_CAUSE INTEGER"
            ]
        }
        try execute("CREATE TABLE ZCALLRECORD (\(columns.joined(separator: ", ")));")
        try execute("""
            CREATE TABLE ZHANDLE (
                Z_PK INTEGER PRIMARY KEY AUTOINCREMENT,
                ZTYPE INTEGER,
                ZNORMALIZEDVALUE VARCHAR,
                ZVALUE VARCHAR
            );
            """)
        try execute("""
            CREATE TABLE \(joinTableName) (
                \(joinCallColumn) INTEGER,
                \(joinHandleColumn) INTEGER
            );
            """)
    }

    @discardableResult
    func insertCall(_ spec: SyntheticCallSpec, checkpointAfter: Bool = false) throws -> Int64 {
        let sql = """
        INSERT INTO ZCALLRECORD (
            ZUNIQUE_ID, ZDATE, ZDURATION, ZORIGINATED, ZANSWERED, ZADDRESS, ZSERVICE_PROVIDER,
            ZREAD, ZHASMESSAGE, ZCALLTYPE, ZCALL_CATEGORY, ZNAME, ZISO_COUNTRY_CODE, ZLOCATION,
            ZORIGINATINGDEVICENAME, ZJUNKCONFIDENCE, ZFILTERED_OUT_REASON, ZBLOCKEDBYEXTENSIONNAME,
            ZDISCONNECTED_CAUSE
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(writer, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw NSError(domain: "CallsFixtureBuilder", code: 2)
        }
        defer { sqlite3_finalize(stmt) }
        bindCallColumns(stmt, spec: spec)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "CallsFixtureBuilder", code: 3)
        }
        let callPK = sqlite3_last_insert_rowid(writer)
        for remote in spec.remoteHandles {
            let handlePK = try internHandle(value: remote.value, normalized: remote.normalized)
            try execute(
                "INSERT INTO \(joinTableName) (\(joinCallColumn), \(joinHandleColumn)) VALUES (\(callPK), \(handlePK));"
            )
        }
        if checkpointAfter {
            try execute("PRAGMA wal_checkpoint(TRUNCATE);")
        }
        return callPK
    }

    private func bindCallColumns(_ stmt: OpaquePointer, spec: SyntheticCallSpec) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        bindOptionalText(stmt, index: 1, value: spec.uniqueID, transient: transient)
        sqlite3_bind_double(stmt, 2, spec.date.timeIntervalSinceReferenceDate)
        sqlite3_bind_double(stmt, 3, spec.duration)
        sqlite3_bind_int(stmt, 4, Int32(spec.originated))
        sqlite3_bind_int(stmt, 5, Int32(spec.answered))
        if let address = spec.address {
            if spec.storeAddressAsBlob {
                let bytes = Array(address.utf8)
                sqlite3_bind_blob(stmt, 6, bytes, Int32(bytes.count), transient)
            } else {
                sqlite3_bind_text(stmt, 6, address, -1, transient)
            }
        } else {
            sqlite3_bind_null(stmt, 6)
        }
        bindOptionalText(stmt, index: 7, value: spec.serviceProvider, transient: transient)
        sqlite3_bind_int(stmt, 8, Int32(spec.read))
        sqlite3_bind_int(stmt, 9, Int32(spec.hasMessage))
        sqlite3_bind_int(stmt, 10, Int32(spec.callType))
        sqlite3_bind_int(stmt, 11, Int32(spec.callCategory))
        bindOptionalText(stmt, index: 12, value: spec.name, transient: transient)
        bindOptionalText(stmt, index: 13, value: spec.isoCountryCode, transient: transient)
        bindOptionalText(stmt, index: 14, value: spec.location, transient: transient)
        bindOptionalText(stmt, index: 15, value: spec.originatingDeviceName, transient: transient)
        bindOptionalInt(stmt, index: 16, value: spec.junkConfidence)
        bindOptionalInt(stmt, index: 17, value: spec.filteredOutReason)
        bindOptionalText(stmt, index: 18, value: spec.blockedByExtensionName, transient: transient)
        bindOptionalInt(stmt, index: 19, value: spec.disconnectedCause)
    }

    private func bindOptionalText(
        _ stmt: OpaquePointer, index: Int32, value: String?, transient: sqlite3_destructor_type
    ) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, transient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalInt(_ stmt: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int(stmt, index, Int32(value))
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func internHandle(value: String, normalized: String?) throws -> Int64 {
        let key = "\(value)|\(normalized ?? "")"
        if let existing = handleIDs[key] { return existing }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var stmt: OpaquePointer?
        let sql = "INSERT INTO ZHANDLE (ZTYPE, ZNORMALIZEDVALUE, ZVALUE) VALUES (2, ?, ?);"
        guard sqlite3_prepare_v2(writer, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw NSError(domain: "CallsFixtureBuilder", code: 4)
        }
        defer { sqlite3_finalize(stmt) }
        bindOptionalText(stmt, index: 1, value: normalized, transient: transient)
        sqlite3_bind_text(stmt, 2, value, -1, transient)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "CallsFixtureBuilder", code: 5)
        }
        let rowID = sqlite3_last_insert_rowid(writer)
        handleIDs[key] = rowID
        return rowID
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "CallsFixtureBuilder", code: 6)
        }
    }

    func writeConfig(_ jsonObject: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: jsonObject, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: homeURL.appendingPathComponent(".config/cobble/config.json"), options: .atomic)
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
        env["COBBLE_BUILD_COMMIT"] = "calls-acceptance-v1"
        return try await TestPermissionHost.start(executable: TestCLI.buildIfMissing(), home: homeURL, environment: env)
    }

    func cleanup() {
        if let writer {
            sqlite3_close(writer)
            self.writer = nil
        }
        try? FileManager.default.removeItem(at: homeURL)
    }

    deinit {
        cleanup()
    }
}

func makePhoneTestEnvironment(fullDiskAccess: TCCGrantState = .granted) -> FixtureSystemEnvironment {
    FixtureSystemEnvironment(snapshot: SystemSnapshot(
        bundleIdentifier: "dev.cobblesmith.Cobblesmith",
        appBundlePath: "/Applications/Cobblesmith.app",
        executionMode: .permissionHost,
        signatureKind: .localCertificate,
        signingIdentity: "Cobblesmith Local Code Signing",
        entitlements: [],
        permissions: PermissionSummary(fullDiskAccess: fullDiskAccess),
        phoneNumberMetadataReady: true,
        bundledSkills: ["phone"]
    ))
}

func decodePhoneJSON(_ stdout: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
}
