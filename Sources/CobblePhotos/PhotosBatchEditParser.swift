import Foundation
import SmithCore

/// One Media Asset's own edits, as one line of `cobble photos edit --jsonl`. An omitted key leaves its field alone.
public struct PhotosBatchEditItem: Codable, Sendable, Equatable {
    public let id: String
    public let caption: String?
    public let clearCaption: Bool?
    public let rating: Int?
    public let favorite: Bool?
    public let hidden: Bool?
    public let creationDate: String?
    public let location: String?
    public let clearLocation: Bool?
    public let addKeywords: [String]?
    public let removeKeywords: [String]?
    public let clearKeywords: Bool?

    public init(
        id: String,
        caption: String? = nil,
        clearCaption: Bool? = nil,
        rating: Int? = nil,
        favorite: Bool? = nil,
        hidden: Bool? = nil,
        creationDate: String? = nil,
        location: String? = nil,
        clearLocation: Bool? = nil,
        addKeywords: [String]? = nil,
        removeKeywords: [String]? = nil,
        clearKeywords: Bool? = nil
    ) {
        self.id = id
        self.caption = caption
        self.clearCaption = clearCaption
        self.rating = rating
        self.favorite = favorite
        self.hidden = hidden
        self.creationDate = creationDate
        self.location = location
        self.clearLocation = clearLocation
        self.addKeywords = addKeywords
        self.removeKeywords = removeKeywords
        self.clearKeywords = clearKeywords
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, caption, clearCaption, rating, favorite, hidden, creationDate, location, clearLocation
        case addKeywords, removeKeywords, clearKeywords
    }

    func request(dryRun: Bool, libraryPath: String?) -> PhotosEditRequest {
        PhotosEditRequest(
            ids: [id], favorite: favorite, hidden: hidden, creationDate: creationDate, location: location,
            clearLocation: clearLocation == true, caption: caption, clearCaption: clearCaption == true,
            rating: rating, addKeywords: addKeywords ?? [], removeKeywords: removeKeywords ?? [],
            clearKeywords: clearKeywords == true, dryRun: dryRun, libraryPath: libraryPath
        )
    }
}

/// Reads and validates per-asset JSONL edits. Every refusal names its 1-based line.
public enum PhotosBatchEditParser {
    public static let maxBytes = 4 * 1024 * 1024
    public static let maxLines = 500

    private typealias Line = (source: String, item: PhotosBatchEditItem)

    public static func parse(_ data: Data) throws -> [PhotosBatchEditItem] {
        guard data.count <= maxBytes else { throw usage("Edit input is limited to 4 MiB.") }
        guard let text = String(data: data, encoding: .utf8) else { throw usage("Edit input is not UTF-8.") }
        // Split on the newline scalar: "\r\n" is one Character, and JSON may hold U+2028 inside a string.
        let lines = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .map { (source: "line \($0.offset + 1)",
                    text: String($0.element).trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.text.isEmpty }
        try checkCount(lines.count)
        let items = try lines.map { (source: $0.source, item: try item($0.text, source: $0.source)) }
        _ = try validated(items, dryRun: true, libraryPath: nil)
        return items.map(\.item)
    }

    /// The edit plan for each operation. The Permission Host receives operations rather than lines, so the
    /// service validates through here again.
    static func plans(
        _ items: [PhotosBatchEditItem], dryRun: Bool, libraryPath: String?
    ) throws -> [PhotoEditPlan] {
        try checkCount(items.count)
        return try validated(items.enumerated().map { (source: "item \($0.offset + 1)", item: $0.element) },
                             dryRun: dryRun, libraryPath: libraryPath)
    }

    private static func validated(_ lines: [Line], dryRun: Bool, libraryPath: String?) throws -> [PhotoEditPlan] {
        var seen: [String: String] = [:]
        return try lines.map { source, item in
            let uuid = PhotosLibraryIdentityBridge.assetUUID(item.id.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !uuid.isEmpty else { throw usage("Input \(source) has an empty \"id\".") }
            if let first = seen.updateValue(source, forKey: uuid) {
                throw usage("Input \(source) repeats the Media Asset on \(first). Merge them into one.")
            }
            // PhotoKit clears a caption set to "", and only an explicit clear flag may clear a field.
            guard item.caption != "" else {
                throw usage("Input \(source) has an empty \"caption\". Use \"clearCaption\": true to clear it.")
            }
            let request = item.request(dryRun: dryRun, libraryPath: libraryPath)
            guard !request.clearKeywords || (request.addKeywords.isEmpty && request.removeKeywords.isEmpty) else {
                throw usage("Input \(source) combines \"clearKeywords\" with keywords to add or remove.")
            }
            do {
                return try PhotoEditPlan(request)
            } catch let error as SmithError {
                throw usage("Input \(source): \(error.message)")
            }
        }
    }

    private static func item(_ line: String, source: String) throws -> PhotosBatchEditItem {
        let data = Data(line.utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw usage("Input \(source) is not a JSON object.")
        }
        let allowed = Set(PhotosBatchEditItem.CodingKeys.allCases.map(\.rawValue))
        if let unknown = object.keys.filter({ !allowed.contains($0) }).min() {
            throw usage("Input \(source) has the unknown key \"\(unknown)\".")
        }
        // Decoding would read null as an omitted key, which hides what the caller meant.
        if let null = object.filter({ $0.value is NSNull }).keys.min() {
            throw usage("Input \(source) sets \"\(null)\" to null. Omit a key to leave its field unchanged.")
        }
        do {
            return try JSONDecoder().decode(PhotosBatchEditItem.self, from: data)
        } catch DecodingError.keyNotFound {
            throw usage("Input \(source) has no \"id\".")
        } catch DecodingError.typeMismatch(_, let context), DecodingError.dataCorrupted(let context) {
            let key = context.codingPath.first?.stringValue ?? "id"
            throw usage("Input \(source) has the wrong type of value for \"\(key)\".")
        }
    }

    private static func checkCount(_ count: Int) throws {
        guard count > 0 else { throw usage("No edits found in the input.") }
        guard count <= maxLines else { throw usage("Edit input is limited to \(maxLines) lines per call.") }
    }

    private static func usage(_ message: String) -> SmithError {
        PhotosErrorTranslator.usage(message)
    }
}
