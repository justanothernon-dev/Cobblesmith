import Foundation
import GrannyCore

struct PhotoFilter {
    var sql = "a.ZTRASHEDSTATE = 0"
    var arguments: [String] = []

    mutating func add(_ predicate: String, _ values: [String] = []) {
        sql += " AND " + predicate
        arguments += values
    }

    mutating func continueAfter(_ cursor: PhotoPageCursor) {
        let date = dateContinuation(cursor)
        guard cursor.sort == .size else { add(date.sql, date.arguments); return }
        let column = PhotosModelConstants.originalFileSize
        if let size = cursor.size {
            add("(\(column) < CAST(? AS INTEGER) OR \(column) IS NULL "
                + "OR (\(column) = CAST(? AS INTEGER) AND \(date.sql)))", [String(size), String(size)] + date.arguments)
        } else {
            add("(\(column) IS NULL AND \(date.sql))", date.arguments)
        }
    }

    private func dateContinuation(_ cursor: PhotoPageCursor) -> (sql: String, arguments: [String]) {
        if let date = cursor.date {
            return ("(a.ZDATECREATED < ? OR (a.ZDATECREATED = ? AND a.ZUUID > ?) OR a.ZDATECREATED IS NULL)",
                    [String(date), String(date), cursor.uuid])
        }
        return ("(a.ZDATECREATED IS NULL AND a.ZUUID > ?)", [cursor.uuid])
    }

    mutating func addScopeAndSize(_ request: PhotosQueryRequest, schema: PhotosSchemaResolver) {
        let scope = schema.assetScopeProjection
        if let requestedScope = request.scope {
            add("\(scope) = ?", [requestedScope.rawValue])
        } else if let shared = request.shared {
            add("\(scope) \(shared ? "!=" : "=") ?", [PhotoAssetScope.personal.rawValue])
        }
        let size = PhotosModelConstants.originalFileSize
        if let minimum = request.minBytes { add("\(size) >= CAST(? AS INTEGER)", [String(minimum)]) }
        if let maximum = request.maxBytes { add("\(size) <= CAST(? AS INTEGER)", [String(maximum)]) }
    }

    mutating func addMediaAndDates(_ request: PhotosQueryRequest, schema: PhotosSchemaResolver) throws {
        for (value, comparison) in [(request.from, ">="), (request.end, "<")] {
            guard let value else { continue }
            guard let date = try? Date(value, strategy: .iso8601) else {
                throw GrannyError(code: "invalid_query",
                                  message: "Use an ISO 8601 timestamp with a time zone.",
                                  exitCode: .usageError)
            }
            add("a.ZDATECREATED \(comparison) ?", [String(date.timeIntervalSinceReferenceDate)])
        }
        if !request.media.isEmpty {
            let predicates = request.media.map { type in
                switch type {
                case .image: return "a.ZKIND = 0"
                case .video: return "a.ZKIND = 1"
                case .selfie: return "x.ZCAMERACAPTUREDEVICE = 1"
                case .spatial: return "a.ZSPATIALTYPE > 0"
                case .raw:
                    let primary = CompactUTITable.rawPredicate(schema.utiProjection)
                    return "(\(primary) OR \(schema.rawAlternatePredicate))"
                default:
                    let code = PhotosModelConstants.mediaSubtypes.first { $0.value == type }?.key
                    return "a.ZKINDSUBTYPE = \(code ?? -1)"
                }
            }
            add("(" + predicates.joined(separator: " OR ") + ")")
        }
    }
}
