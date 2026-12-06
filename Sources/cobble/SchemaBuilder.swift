import Foundation
import SmithCore

struct SchemaTargetDescriptor: Sendable {
    let id: String
    let kind: String
    let title: String
    let build: @Sendable (OutputView?) -> JSONValue

    init(id: String, kind: String, title: String, build: @escaping @Sendable () -> JSONValue) {
        self.id = id
        self.kind = kind
        self.title = title
        self.build = { _ in build() }
    }

    init(
        id: String,
        kind: String,
        title: String,
        defaultView: OutputView = .summary,
        build: @escaping @Sendable (OutputView) -> JSONValue
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.build = { build($0 ?? defaultView) }
    }
}

enum SchemaBuilder {
    static let draft202012 = "https://json-schema.org/draft/2020-12/schema"
    static let baseID = "https://cobblesmith.dev/schemas"

    static func document(
        id: String,
        title: String,
        description: String,
        properties: [String: JSONValue],
        required: [String] = [],
        additionalProperties: JSONValue? = nil
    ) -> JSONValue {
        var root: [String: JSONValue] = [
            "$schema": .string(draft202012),
            "$id": .string("\(baseID)/\(id).schema.json"),
            "title": .string(title),
            "description": .string(description),
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            root["required"] = .array(required.map(JSONValue.string))
        }
        if let additionalProperties {
            root["additionalProperties"] = additionalProperties
        }
        return .object(root)
    }

    static func listResponse(
        id: String,
        title: String,
        description: String,
        outcomeExtras: [String: JSONValue] = [:],
        item: JSONValue
    ) -> JSONValue {
        var properties: [String: JSONValue] = [
            "nextCursor": string("Opaque pagination cursor when more items are available."),
            "warnings": array(
                items: string(),
                description: "Non-fatal coverage or runtime warnings.",
                defaultEmpty: true
            ),
            "total": integer("Total matching items when known."),
            "dryRun": boolean("Whether the command ran in preview mode.", defaultFalse: true),
            "results": .object(["type": .string("array"), "items": item])
        ]
        for (key, value) in outcomeExtras {
            properties[key] = value
        }
        return document(
            id: id,
            title: title,
            description: description,
            properties: properties,
            required: ["results"],
            additionalProperties: .bool(false)
        )
    }

    static func singletonResponse(
        id: String,
        title: String,
        description: String,
        properties: [String: JSONValue],
        required: [String] = [],
        additionalProperties: JSONValue? = nil
    ) -> JSONValue {
        document(
            id: id,
            title: title,
            description: description,
            properties: properties,
            required: required,
            additionalProperties: additionalProperties
        )
    }

    static func envelope(
        id: String,
        title: String,
        description: String,
        meta: JSONValue = smithMetaSchema(),
        item: JSONValue
    ) -> JSONValue {
        document(
            id: id,
            title: title,
            description: description,
            properties: [
                "meta": meta,
                "results": .object(["type": .string("array"), "items": item])
            ],
            required: ["meta", "results"]
        )
    }

    static func object(
        properties: [String: JSONValue],
        required: [String] = [],
        description: String? = nil,
        additionalProperties: JSONValue? = nil
    ) -> JSONValue {
        var node: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties)
        ]
        if let description { node["description"] = .string(description) }
        if !required.isEmpty { node["required"] = .array(required.map(JSONValue.string)) }
        if let additionalProperties { node["additionalProperties"] = additionalProperties }
        return .object(node)
    }

    static func string(_ description: String? = nil, enumValues: [String]? = nil) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("string")]
        if let description { node["description"] = .string(description) }
        if let enumValues { node["enum"] = .array(enumValues.map(JSONValue.string)) }
        return .object(node)
    }

    static func integer(_ description: String? = nil, constValue: Int? = nil) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("integer")]
        if let description { node["description"] = .string(description) }
        if let constValue { node["const"] = .int(constValue) }
        return .object(node)
    }

    static func number(_ description: String? = nil) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("number")]
        if let description { node["description"] = .string(description) }
        return .object(node)
    }

    static func boolean(_ description: String? = nil, defaultFalse: Bool = false) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("boolean")]
        if let description { node["description"] = .string(description) }
        if defaultFalse { node["default"] = .bool(false) }
        return .object(node)
    }

    static func array(items: JSONValue, description: String? = nil, defaultEmpty: Bool = false) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("array"), "items": items]
        if let description { node["description"] = .string(description) }
        if defaultEmpty { node["default"] = .array([]) }
        return .object(node)
    }

    static func anyObject() -> JSONValue {
        object(properties: [:], additionalProperties: .bool(true))
    }

    static func smithMetaSchema() -> JSONValue {
        object(
            properties: [
                "command": string("Executed command name."),
                "version": string("Cobblesmith CLI version."),
                "commit": string("Build commit identifier."),
                "contactsAccess": string("Observed Contacts privacy grant."),
                "partial": boolean("Whether results are partial.", defaultFalse: true),
                "partialFailure": boolean("Whether one or more batch items failed.", defaultFalse: true),
                "warnings": array(items: string(), description: "Non-fatal warnings.", defaultEmpty: true),
                "nextCursor": string("Opaque pagination cursor."),
                "automatedHidden": integer("Count of hidden automated items."),
                "query": string("Normalized query string."),
                "dryRun": boolean("Whether the command ran in preview mode.", defaultFalse: true)
            ],
            required: ["command"]
        )
    }
}
