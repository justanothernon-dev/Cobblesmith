import Foundation
import SmithCore
import SmithSQLite

/// Strictly read-only access to Messages database snapshots
/// for PNG attachment path fallback, indexed pre-filtering, and fast unread/latest-message checks.
public struct SQLiteChatStore: Sendable {
    private static let readPolicy = SmithSQLitePolicy(
        busyTimeoutMilliseconds: 250,
        maxBusyRetries: 3,
        retryBackoffMilliseconds: 40
    )

    public let databaseURL: URL

    public init(databaseURL: URL = Self.defaultDatabaseURL()) {
        self.databaseURL = databaseURL
    }

    public static func defaultDatabaseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Messages", isDirectory: true)
            .appendingPathComponent("chat.db", isDirectory: false)
    }

    /// Runs all queries in one snapshot. Setup retries busy locks before running the closure at most once.
    func withReadOnlyDatabase<T>(_ body: (SmithSQLiteConnection) throws -> T) throws -> T {
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: databaseURL.path, policy: Self.readPolicy, body)
        } catch let error as SmithSQLiteError {
            switch error {
            case .permissionDenied, .notFound, .unavailable, .notReadOnly:
                throw SmithError(
                    code: "messages_database_unavailable",
                    message: "Unable to open the Messages database read-only.",
                    exitCode: .permissionOrGuardBlocked,
                    missingPermission: "full_disk_access",
                    remediation: "Grant Full Disk Access to Cobblesmith, then run cobble doctor."
                )
            case let .queryFailed(_, message), let .busy(_, message), let .readOnlyViolation(_, message):
                throw SmithError(
                    code: "messages_database_query_failed",
                    message: "Messages database query failed: \(message)",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
        }
    }

    public func isQueryOnlyEnabled() throws -> Bool {
        try withReadOnlyDatabase { connection in
            try connection.isQueryOnly
        }
    }

    public func attemptWriteProbeForTesting() throws {
        try withReadOnlyDatabase { connection in
            do {
                try connection.execute("CREATE TABLE cobble_write_probe (value INTEGER)")
            } catch SmithSQLiteError.readOnlyViolation(_, let message) {
                throw SmithError(
                    code: "messages_database_read_only",
                    message: "The Messages database is read-only: \(message)",
                    exitCode: .permissionOrGuardBlocked
                )
            }
        }
    }

    /// Looks up `attachment.filename` by `guid`, expands a leading `~/` against `homeDirectoryURL`,
    /// and reports `loading: true` when the file is not on disk (for example, still in iCloud).
    public func resolveAttachmentLocalPath(
        attachmentGuid: String,
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()
    ) throws -> AttachmentPathResolution {
        let storedName: String?? = try withReadOnlyDatabase { connection in
            try connection.query(
                "SELECT filename FROM attachment WHERE guid = ? LIMIT 1",
                bindings: [.text(attachmentGuid)]
            ) { $0.string(at: 0) }.first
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
}
