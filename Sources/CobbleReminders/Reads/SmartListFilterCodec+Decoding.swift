import Foundation
import SmithCore

// Supports the two filter representations observed by remctl (MIT).
extension SmartListFilterCodec {
    public static func decode(_ data: Data) throws -> (encoding: String, summary: String) {
        if let summary = summarize(data) { return ("json", summary) }
        if let json = RemindersPropertyArchive(data: data)?.data(for: "data"), let summary = summarize(json) {
            return ("keyed_archive_json", summary)
        }
        throw SmithError(code: "invalid_smart_list_filter", message: "Unsupported Smart List filter data.",
                          exitCode: .usageError)
    }

    private static func summarize(_ data: Data) -> String? {
        guard String(bytes: data, encoding: .utf8) != nil,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let canonical = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return nil
        }
        return String(bytes: canonical, encoding: .utf8)
    }
}
