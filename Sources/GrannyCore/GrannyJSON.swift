import CoreFoundation
import Foundation

/// Metadata accompanying every successful command response envelope.
public struct GrannyMeta: Codable, Sendable, Equatable {
    public let command: String
    public let version: String?
    public let commit: String?
    public let contactsAccess: String?
    public let partialFailure: Bool
    public let warnings: [String]

    public init(
        command: String,
        version: String? = nil,
        commit: String? = nil,
        contactsAccess: String? = nil,
        partialFailure: Bool = false,
        warnings: [String] = []
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.contactsAccess = contactsAccess
        self.partialFailure = partialFailure
        self.warnings = warnings
    }
}

/// Top-level JSON envelope for successful command responses: `{"meta": {...}, "results": [...]}`.
public struct GrannyResponseEnvelope<Item: Encodable & Sendable>: Encodable, Sendable {
    public let meta: GrannyMeta
    public let results: [Item]

    public init(meta: GrannyMeta, results: [Item]) {
        self.meta = meta
        self.results = results
    }
}

/// Compact plain-JSON encoder that preserves top-level envelope keys while omitting
/// empty strings, empty arrays, nulls, and false booleans from nested object properties.
public enum GrannyJSON {
    private static let preservedRootKeys: Set<String> = ["meta", "results", "error"]

    public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let rawData = try encoder.encode(value)
        let jsonObject = try JSONSerialization.jsonObject(with: rawData, options: [.fragmentsAllowed])
        let compacted = compactValue(jsonObject, isRoot: true)
        return try JSONSerialization.data(
            withJSONObject: compacted,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
    }

    public static func encodeToString<Value: Encodable>(_ value: Value) throws -> String {
        let data = try encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw GrannyError(
                code: "encoding_failed",
                message: "Failed to convert encoded JSON data to UTF-8.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return text
    }

    private static func compactValue(_ value: Any, isRoot: Bool) -> Any {
        if let dictionary = value as? [String: Any] {
            var compacted: [String: Any] = [:]
            compacted.reserveCapacity(dictionary.count)
            for (key, nestedValue) in dictionary {
                if isRoot && preservedRootKeys.contains(key) {
                    compacted[key] = compactValue(nestedValue, isRoot: false)
                    continue
                }
                if shouldOmitProperty(nestedValue) {
                    continue
                }
                let cleaned = compactValue(nestedValue, isRoot: false)
                if shouldOmitProperty(cleaned) {
                    continue
                }
                compacted[key] = cleaned
            }
            return compacted
        }

        if let array = value as? [Any] {
            return array.map { compactValue($0, isRoot: false) }
        }

        return value
    }

    private static func shouldOmitProperty(_ value: Any) -> Bool {
        if value is NSNull {
            return true
        }
        if let string = value as? String {
            return string.isEmpty
        }
        if let array = value as? [Any] {
            return array.isEmpty
        }
        if let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return !number.boolValue
        }
        return false
    }
}
