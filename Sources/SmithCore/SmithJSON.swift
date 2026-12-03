import CoreFoundation
import Foundation

/// Metadata accompanying every successful command response envelope.
public struct SmithMeta: Codable, Sendable, Equatable {
    public let command: String
    public let version: String?
    public let commit: String?
    public let contactsAccess: String?
    public let partial: Bool
    public let partialFailure: Bool
    public let warnings: [String]
    public let nextCursor: String?
    public let automatedHidden: Int?
    public let query: String?
    public let dryRun: Bool

    public init(
        command: String,
        version: String? = nil,
        commit: String? = nil,
        contactsAccess: String? = nil,
        partial: Bool = false,
        partialFailure: Bool = false,
        warnings: [String] = [],
        nextCursor: String? = nil,
        automatedHidden: Int? = nil,
        query: String? = nil,
        dryRun: Bool = false
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.contactsAccess = contactsAccess
        self.partial = partial
        self.partialFailure = partialFailure
        self.warnings = warnings
        self.nextCursor = nextCursor
        self.automatedHidden = automatedHidden.flatMap { $0 > 0 ? $0 : nil }
        self.query = query
        self.dryRun = dryRun
    }
}

/// Top-level JSON envelope for successful command responses: `{"meta": {...}, "results": [...]}`.
public struct SmithResponseEnvelope<Item: Encodable & Sendable>: Encodable, Sendable, SmithJSONModel {
    public let meta: SmithMeta
    public let results: [Item]

    public init(meta: SmithMeta, results: [Item]) {
        self.meta = meta
        self.results = results
    }

    public static var preservedFalseKeys: Set<String> {
        SmithJSON.modelPreservedFalseKeys(SmithMeta.self).union(SmithJSON.modelPreservedFalseKeys(Item.self))
    }

    public static var preservedEmptyArrayKeys: Set<String> {
        SmithJSON.modelPreservedEmptyArrayKeys(SmithMeta.self).union(SmithJSON.modelPreservedEmptyArrayKeys(Item.self))
    }

    public static var preservedEmptyKeys: Set<String> {
        SmithJSON.modelPreservedEmptyKeys(SmithMeta.self).union(SmithJSON.modelPreservedEmptyKeys(Item.self))
    }
}

/// Generic top-level JSON envelope allowing domain modules to supply typed metadata.
public struct SmithEnvelope<Meta: Encodable & Sendable, Item: Encodable & Sendable>: Encodable, Sendable,
    SmithJSONModel {
    public let meta: Meta
    public let results: [Item]

    public init(meta: Meta, results: [Item]) {
        self.meta = meta
        self.results = results
    }

    public static var preservedFalseKeys: Set<String> {
        SmithJSON.modelPreservedFalseKeys(Meta.self).union(SmithJSON.modelPreservedFalseKeys(Item.self))
    }

    public static var preservedEmptyArrayKeys: Set<String> {
        SmithJSON.modelPreservedEmptyArrayKeys(Meta.self).union(SmithJSON.modelPreservedEmptyArrayKeys(Item.self))
    }

    public static var preservedEmptyKeys: Set<String> {
        SmithJSON.modelPreservedEmptyKeys(Meta.self).union(SmithJSON.modelPreservedEmptyKeys(Item.self))
    }
}

/// Declares output-model keys whose `false` booleans, empty arrays, or empty strings
/// carry domain meaning and must survive compact JSON encoding.
public protocol SmithJSONModel {
    static var preservedFalseKeys: Set<String> { get }
    static var preservedEmptyArrayKeys: Set<String> { get }
    static var preservedEmptyKeys: Set<String> { get }
}

public extension SmithJSONModel {
    static var preservedFalseKeys: Set<String> { [] }
    static var preservedEmptyArrayKeys: Set<String> { [] }
    static var preservedEmptyKeys: Set<String> { [] }
}

/// Compact plain-JSON encoder that preserves top-level envelope keys while omitting
/// empty strings, empty arrays, nulls, and false booleans from nested object properties.
public enum SmithJSON {
    private static let preservedRootKeys: Set<String> = ["meta", "results", "error"]

    public static func encode<Value: Encodable>(
        _ value: Value,
        full: Bool = false,
        preservingFalseFor keys: Set<String> = [],
        preservingEmptyArraysFor emptyArrayKeys: Set<String> = [],
        preservingEmptyFor emptyKeys: Set<String> = []
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let rawData = try encoder.encode(value)
        let jsonObject = try JSONSerialization.jsonObject(with: rawData, options: [.fragmentsAllowed])
        let rules = CompactionRules(
            full: full,
            falseKeys: keys.union(modelPreservedFalseKeys(Value.self)),
            emptyArrayKeys: emptyArrayKeys.union(modelPreservedEmptyArrayKeys(Value.self)),
            emptyKeys: emptyKeys.union(modelPreservedEmptyKeys(Value.self))
        )
        let compacted = compactValue(jsonObject, isRoot: true, rules: rules)
        return try JSONSerialization.data(
            withJSONObject: compacted,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
    }

    static func modelPreservedFalseKeys<T>(_ type: T.Type) -> Set<String> {
        (type as? any SmithJSONModel.Type)?.preservedFalseKeys ?? []
    }

    static func modelPreservedEmptyArrayKeys<T>(_ type: T.Type) -> Set<String> {
        (type as? any SmithJSONModel.Type)?.preservedEmptyArrayKeys ?? []
    }

    static func modelPreservedEmptyKeys<T>(_ type: T.Type) -> Set<String> {
        (type as? any SmithJSONModel.Type)?.preservedEmptyKeys ?? []
    }

    public static func encodeToString<Value: Encodable>(
        _ value: Value,
        full: Bool = false,
        preservingFalseFor keys: Set<String> = [],
        preservingEmptyArraysFor emptyArrayKeys: Set<String> = [],
        preservingEmptyFor emptyKeys: Set<String> = []
    ) throws -> String {
        let data = try encode(
            value,
            full: full,
            preservingFalseFor: keys,
            preservingEmptyArraysFor: emptyArrayKeys,
            preservingEmptyFor: emptyKeys
        )
        guard let text = String(data: data, encoding: .utf8) else {
            throw SmithError(
                code: "encoding_failed",
                message: "Failed to convert encoded JSON data to UTF-8.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        return text
    }

    private struct CompactionRules {
        let full: Bool
        let falseKeys: Set<String>
        let emptyArrayKeys: Set<String>
        let emptyKeys: Set<String>
    }

    private static func compactValue(_ value: Any, isRoot: Bool, rules: CompactionRules) -> Any {
        if let dictionary = value as? [String: Any] {
            var compacted: [String: Any] = [:]
            compacted.reserveCapacity(dictionary.count)
            for (key, nestedValue) in dictionary {
                if isRoot && preservedRootKeys.contains(key) {
                    compacted[key] = compactValue(nestedValue, isRoot: false, rules: rules)
                    continue
                }
                if shouldOmitProperty(nestedValue, key: key, rules: rules) {
                    continue
                }
                let cleaned = compactValue(nestedValue, isRoot: false, rules: rules)
                if shouldOmitProperty(cleaned, key: key, rules: rules) {
                    continue
                }
                compacted[key] = cleaned
            }
            return compacted
        }

        if let array = value as? [Any] {
            return array.map { compactValue($0, isRoot: false, rules: rules) }
        }

        return value
    }

    private static func shouldOmitProperty(_ value: Any, key: String, rules: CompactionRules) -> Bool {
        if value is NSNull {
            return true
        }
        if rules.full {
            return false
        }
        let preservesEmpty = rules.emptyKeys.contains(key)
        if !preservesEmpty, let string = value as? String {
            return string.isEmpty
        }
        if let array = value as? [Any] {
            return array.isEmpty && !preservesEmpty && !rules.emptyArrayKeys.contains(key)
        }
        if !rules.falseKeys.contains(key), let number = value as? NSNumber,
           CFGetTypeID(number) == CFBooleanGetTypeID() {
            return !number.boolValue
        }
        return false
    }
}
