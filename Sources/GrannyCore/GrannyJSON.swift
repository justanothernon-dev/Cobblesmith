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

    public static func encode<Value: Encodable>(
        _ value: Value,
        preservingFalseFor keys: Set<String> = [],
        preservingEmptyFor emptyKeys: Set<String> = []
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let rawData = try encoder.encode(value)
        let jsonObject = try JSONSerialization.jsonObject(with: rawData, options: [.fragmentsAllowed])
        let compacted = compactValue(
            jsonObject,
            isRoot: true,
            preservingFalseFor: keys,
            preservingEmptyFor: emptyKeys
        )
        return try JSONSerialization.data(
            withJSONObject: compacted,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
    }

    public static func encodeToString<Value: Encodable>(
        _ value: Value,
        preservingFalseFor keys: Set<String> = [],
        preservingEmptyFor emptyKeys: Set<String> = []
    ) throws -> String {
        let data = try encode(value, preservingFalseFor: keys, preservingEmptyFor: emptyKeys)
        guard let text = String(data: data, encoding: .utf8) else {
            throw GrannyError(
                code: "encoding_failed",
                message: "Failed to convert encoded JSON data to UTF-8.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return text
    }

    private static func compactValue(
        _ value: Any,
        isRoot: Bool,
        preservingFalseFor keys: Set<String>,
        preservingEmptyFor emptyKeys: Set<String>
    ) -> Any {
        if let dictionary = value as? [String: Any] {
            var compacted: [String: Any] = [:]
            compacted.reserveCapacity(dictionary.count)
            for (key, nestedValue) in dictionary {
                if isRoot && preservedRootKeys.contains(key) {
                    compacted[key] = compactValue(
                        nestedValue,
                        isRoot: false,
                        preservingFalseFor: keys,
                        preservingEmptyFor: emptyKeys
                    )
                    continue
                }
                let preservesFalse = keys.contains(key)
                let preservesEmpty = emptyKeys.contains(key)
                if shouldOmitProperty(nestedValue, preservesFalse: preservesFalse, preservesEmpty: preservesEmpty) {
                    continue
                }
                let cleaned = compactValue(
                    nestedValue,
                    isRoot: false,
                    preservingFalseFor: keys,
                    preservingEmptyFor: emptyKeys
                )
                if shouldOmitProperty(cleaned, preservesFalse: preservesFalse, preservesEmpty: preservesEmpty) {
                    continue
                }
                compacted[key] = cleaned
            }
            return compacted
        }

        if let array = value as? [Any] {
            return array.map {
                compactValue($0, isRoot: false, preservingFalseFor: keys, preservingEmptyFor: emptyKeys)
            }
        }

        return value
    }

    private static func shouldOmitProperty(_ value: Any, preservesFalse: Bool, preservesEmpty: Bool) -> Bool {
        if value is NSNull {
            return true
        }
        if !preservesEmpty, let string = value as? String {
            return string.isEmpty
        }
        if !preservesEmpty, let array = value as? [Any] {
            return array.isEmpty
        }
        if !preservesFalse, let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return !number.boolValue
        }
        return false
    }
}
