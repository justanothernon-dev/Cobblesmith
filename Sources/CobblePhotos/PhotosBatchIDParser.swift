import Foundation
import SmithCore

/// Media Asset IDs resolved from piped or file input.
public struct PhotosBatchIDs: Sendable, Equatable {
    public static let partialPageWarning =
        "Only one page was piped: the input had a nextCursor, so further matches were not included."

    public let ids: [String]
    /// The piped JSON page said more results exist.
    public let hasMorePages: Bool

    public init(ids: [String], hasMorePages: Bool = false) {
        self.ids = ids
        self.hasMorePages = hasMorePages
    }

    /// Adds the partial-page warning to a write response.
    public func annotating<Item: Encodable & Sendable>(_ page: PhotosResult<Item>) -> PhotosResult<Item> {
        guard hasMorePages else { return page }
        let outcome = SmithOutcome(
            nextCursor: page.outcome.nextCursor,
            warnings: (page.outcome.warnings ?? []) + [Self.partialPageWarning],
            total: page.outcome.total,
            dryRun: page.outcome.dryRun
        )
        return PhotosResult(outcome: outcome, extras: page.extras, results: page.results,
                            hasBatchPartialFailure: page.hasBatchPartialFailure)
    }
}

/// Reads Media Asset IDs from a Cobblesmith JSON page, JSONL, or one identifier per line.
public enum PhotosBatchIDParser {
    public static let maxBytes = 4 * 1024 * 1024
    public static let maxIDs = 500

    private typealias Found = (id: String, source: String)

    public static func parse(_ data: Data) throws -> PhotosBatchIDs {
        guard data.count <= maxBytes else { throw usage("Media Asset ID input is limited to 4 MiB.") }
        guard let text = String(data: data, encoding: .utf8) else {
            throw usage("Media Asset ID input is not UTF-8.")
        }
        let object = jsonObject(data)
        let found: [Found]
        var hasMorePages = false
        if let object, object["results"] != nil || (object["error"] != nil && object["id"] == nil) {
            found = try page(object)
            hasMorePages = (object["nextCursor"] as? String)?.isEmpty == false
        } else {
            found = try lines(text)
        }
        let ids = try canonical(found)
        return PhotosBatchIDs(ids: ids, hasMorePages: hasMorePages)
    }

    public static func canonical(_ raw: [String]) throws -> [String] {
        try canonical(raw.enumerated().map { ($0.element, "item \($0.offset + 1)") })
    }

    private static func canonical(_ found: [Found]) throws -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for (raw, source) in found {
            let id = PhotosLibraryIdentityBridge.assetUUID(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !id.isEmpty else { throw PhotosErrorTranslator.usage("Input \(source) is not a Media Asset ID.") }
            if seen.insert(id).inserted { ids.append(id) }
        }
        guard !ids.isEmpty else { throw PhotosErrorTranslator.usage("No Media Asset IDs found in the input.") }
        guard ids.count <= maxIDs else {
            throw PhotosErrorTranslator.usage("Media Asset ID input is limited to \(maxIDs) unique IDs per call.")
        }
        return ids
    }

    private static func page(_ object: [String: Any]) throws -> [Found] {
        try rejectError(object, source: "page")
        guard let results = object["results"] as? [Any] else { throw usage("Input \"results\" is not an array.") }
        return try results.enumerated().compactMap { index, item in
            let source = "item \(index + 1)"
            guard let item = item as? [String: Any] else { throw usage("Input \(source) is not a JSON object.") }
            return try found(in: item, source: source)
        }
    }

    private static func lines(_ text: String) throws -> [Found] {
        // Split on the newline scalar: "\r\n" is one Character, and JSON may hold U+2028 inside a string.
        try text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .compactMap { index, scalars in
                let line = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
                let source = "line \(index + 1)"
                guard !line.isEmpty else { return nil }
                guard line.hasPrefix("{") else { return (line, source) }
                guard let object = jsonObject(Data(line.utf8)) else {
                    throw usage("Input \(source) is not a JSON object.")
                }
                if object["id"] == nil { try rejectError(object, source: source) }
                return try found(in: object, source: source)
            }
    }

    /// Failed classifications and search hits from another domain contribute no Media Asset ID.
    private static func found(in item: [String: Any], source: String) throws -> Found? {
        if let error = item["error"], !(error is NSNull) { return nil }
        let key: String
        if let domain = item["domain"] {
            guard domain as? String == "photos" else { return nil }
            key = "id"
        } else {
            key = item["mediaAssetId"] == nil ? "id" : "mediaAssetId"
        }
        guard let id = item[key] as? String else { throw usage("Input \(source) has no \"\(key)\" string.") }
        return (id, source)
    }

    private static func rejectError(_ object: [String: Any], source: String) throws {
        guard object["error"] == nil else {
            throw usage("Input \(source) is an error response, not Media Asset IDs. Fix the command that piped it.")
        }
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func usage(_ message: String) -> SmithError { PhotosErrorTranslator.usage(message) }
}
