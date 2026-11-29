import Foundation
import GrannyCore
import SQLite3

/// Narrow strictly read-only SQLite3 helper (`SQLITE_OPEN_READONLY` + `PRAGMA query_only = ON`)
/// for PNG attachment path fallback, indexed pre-filtering, and fast unread/latest-message checks.
public struct SQLiteChatStore: Sendable {
    public let databaseURL: URL

    public init(databaseURL: URL = Self.defaultDatabaseURL()) {
        self.databaseURL = databaseURL
    }

    public static func defaultDatabaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Messages", isDirectory: true)
            .appendingPathComponent("chat.db", isDirectory: false)
    }

    /// Opens a fresh read-only connection with `query_only` on, runs `body`, and closes it.
    /// Later slices extend `SQLiteChatStore` in their own files through this helper.
    func withReadOnlyDatabase<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let openStatus = sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READONLY, nil)
        guard openStatus == SQLITE_OK, let database = handle else {
            let detail = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "status \(openStatus)"
            sqlite3_close(handle)
            throw GrannyError(
                code: "messages_database_unavailable",
                message: "Unable to open the Messages database read-only: \(detail)",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "full_disk_access",
                remediation: "Grant Full Disk Access to Granny, then run granny doctor."
            )
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "PRAGMA query_only = ON", nil, nil, nil) == SQLITE_OK else {
            throw Self.queryError(database, context: "enable query_only")
        }
        return try body(database)
    }

    public func isQueryOnlyEnabled() throws -> Bool {
        try withReadOnlyDatabase { database in
            let statement = try Self.prepare(database, sql: "PRAGMA query_only")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw Self.queryError(database, context: "read query_only")
            }
            return sqlite3_column_int(statement, 0) == 1
        }
    }

    public func attemptWriteProbeForTesting() throws {
        try withReadOnlyDatabase { database in
            let status = sqlite3_exec(database, "CREATE TABLE granny_write_probe (value INTEGER)", nil, nil, nil)
            guard status == SQLITE_OK else {
                throw GrannyError(
                    code: "messages_database_read_only",
                    message: "The Messages database is read-only: \(String(cString: sqlite3_errmsg(database)))",
                    exitCode: .permissionOrGuardBlocked
                )
            }
        }
    }

    /// Looks up `attachment.filename` by `guid`, expands a leading `~/` against `homeDirectoryURL`,
    /// and reports `loading: true` when the file is not on disk (for example, still in iCloud).
    public func resolveAttachmentLocalPath(
        attachmentGuid: String,
        homeDirectoryURL: URL = GrannyPaths.homeDirectoryURL()
    ) throws -> AttachmentPathResolution {
        let storedName: String?? = try withReadOnlyDatabase { database in
            let statement = try Self.prepare(
                database,
                sql: "SELECT filename FROM attachment WHERE guid = ? LIMIT 1"
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, attachmentGuid, -1, Self.transientDestructor)
            let stepStatus = sqlite3_step(statement)
            if stepStatus == SQLITE_DONE {
                return nil
            }
            guard stepStatus == SQLITE_ROW else {
                throw Self.queryError(database, context: "read attachment filename")
            }
            return sqlite3_column_text(statement, 0).map { String(cString: $0) }
        }
        guard let storedName else {
            return AttachmentPathResolution(path: nil, loading: false)
        }
        guard let storedName, !storedName.isEmpty else {
            return AttachmentPathResolution(path: nil, loading: true)
        }
        let expandedPath = storedName.hasPrefix("~/")
            ? homeDirectoryURL.appendingPathComponent(String(storedName.dropFirst(2))).path
            : storedName
        guard FileManager.default.fileExists(atPath: expandedPath) else {
            return AttachmentPathResolution(path: nil, loading: true)
        }
        return AttachmentPathResolution(path: expandedPath, loading: false)
    }

    static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func prepare(_ database: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw queryError(database, context: "prepare query")
        }
        return statement
    }

    static func queryError(_ database: OpaquePointer, context: String) -> GrannyError {
        GrannyError(
            code: "messages_database_query_failed",
            message: "Messages database query failed (\(context)): \(String(cString: sqlite3_errmsg(database)))",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
