import Foundation
import SmithCore
import SmithMLContract
import SmithSQLite

/// Three-table zero-plaintext SQLite store (`index_meta`, `index_items`, `index_vectors`) at `0600` mode.
public final class SemanticIndexDatabase {
    public static let schemaVersion = "1"
    public static let defaultStaleAfterHours = 24

    public let url: URL
    public var sqlObserver: ((String, [SmithSQLiteValue]) -> Void)?

    public static func defaultURL(home: URL = SmithPaths.homeDirectoryURL()) -> URL {
        home.appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("state", isDirectory: true)
            .appendingPathComponent("cobble", isDirectory: true)
            .appendingPathComponent("semantic-index.sqlite", isDirectory: false)
    }

    public init(url: URL = SemanticIndexDatabase.defaultURL()) throws {
        self.url = url
        throw SmithError(code: "not_implemented", message: "SemanticIndexDatabase pending Slice 5")
    }

    public static func inspectStatus(
        at url: URL = SemanticIndexDatabase.defaultURL(),
        now: Date = Date(),
        staleAfterHours: Int = SemanticIndexDatabase.defaultStaleAfterHours
    ) throws -> SearchIndexStatus {
        _ = (url, now, staleAfterHours)
        throw SmithError(code: "not_implemented", message: "SemanticIndexDatabase.inspectStatus pending Slice 5")
    }

    public func itemCount(domain: SearchDomainKind? = nil) throws -> Int {
        _ = domain
        throw SmithError(code: "not_implemented", message: "SemanticIndexDatabase.itemCount pending Slice 5")
    }

    public func rebuild() throws {
        throw SmithError(code: "not_implemented", message: "SemanticIndexDatabase.rebuild pending Slice 5")
    }
}
