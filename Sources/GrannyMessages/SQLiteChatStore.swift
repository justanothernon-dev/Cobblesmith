import Foundation
import GrannyCore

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

    public func isQueryOnlyEnabled() throws -> Bool {
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func attemptWriteProbeForTesting() throws {
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func resolveAttachmentLocalPath(
        attachmentGuid: String,
        homeDirectoryURL: URL = GrannyPaths.homeDirectoryURL()
    ) throws -> AttachmentPathResolution {
        _ = (attachmentGuid, homeDirectoryURL)
        throw GrannyError(
            code: "not_implemented",
            message: "SQLiteChatStore is not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
