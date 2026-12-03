import Foundation
import SmithCore

struct SchemaTargetDescriptor: Sendable {
    let id: String
    let kind: String
    let title: String
    let build: @Sendable () -> JSONValue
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

enum SchemaCatalog {
    static let allTargets: [SchemaTargetDescriptor] =
        configAndCoreTargets + messagesTargets + calendarAndContactsTargets
        + remindersTargets + photosTargets + memosAndTranscribeTargets

    private static let targetsByID: [String: SchemaTargetDescriptor] = Dictionary(
        uniqueKeysWithValues: allTargets.map { ($0.id, $0) }
    )

    static func schema(for id: String) -> JSONValue? {
        targetsByID[id]?.build()
    }

    // MARK: - Config, Scopes, and Core Targets

    private static var configAndCoreTargets: [SchemaTargetDescriptor] {
        [
            .init(id: "config", kind: "config", title: "Cobblesmith Configuration", build: configSchema),
            .init(id: "scopes", kind: "config", title: "Cobblesmith Scope Store", build: scopesSchema),
            .init(id: "error", kind: "envelope", title: "Cobblesmith Error Envelope", build: errorSchema),
            .init(id: "doctor", kind: "command", title: "cobble doctor Output", build: doctorSchema),
            .init(id: "authorize", kind: "command", title: "cobble authorize Output", build: authorizeSchema),
            .init(id: "stop-host", kind: "command", title: "cobble stop-host Output", build: stopHostSchema),
            .init(id: "scope.create", kind: "command", title: "cobble scope create Output", build: scopeCreateSchema),
            .init(id: "scope.list", kind: "command", title: "cobble scope list Output", build: scopeListSchema),
            .init(id: "scope.revoke", kind: "command", title: "cobble scope revoke Output", build: scopeRevokeSchema)
        ]
    }

    private static func configSchema() -> JSONValue {
        let messagesConfig = SchemaBuilder.object(properties: [
            "autoMarkRead": SchemaBuilder.boolean("Clear unread state after verified writes."),
            "defaultDryRun": SchemaBuilder.boolean("Preview writes by default.", defaultFalse: true),
            "writeHostIdleTimeout": SchemaBuilder.string("Write host idle timeout duration or never."),
            "secondaryIdleTimeout": SchemaBuilder.string("Secondary host idle timeout duration."),
            "primaryInstance": SchemaBuilder.boolean("Target primary Messages instance.", defaultFalse: true)
        ])
        let calendarRule = SchemaBuilder.object(
            properties: [
                "title": SchemaBuilder.string("Calendar title."),
                "source": SchemaBuilder.string("Calendar source name."),
                "days": SchemaBuilder.array(items: SchemaBuilder.string(enumValues: [
                    "mon", "tue", "wed", "thu", "fri", "sat", "sun"
                ]))
            ],
            required: ["title"]
        )
        let calendarConfig = SchemaBuilder.object(properties: [
            "calendars": SchemaBuilder.array(items: calendarRule),
            "defaultCalendar": .object([
                "oneOf": .array([
                    SchemaBuilder.string("Default Calendar title."),
                    SchemaBuilder.object(
                        properties: ["title": SchemaBuilder.string(), "source": SchemaBuilder.string()],
                        required: ["title"]
                    )
                ])
            ])
        ])
        return SchemaBuilder.document(
            id: "config",
            title: "Cobblesmith Configuration",
            description: "Persistent user configuration stored at ~/.config/cobble/config.json.",
            properties: [
                "$schema": SchemaBuilder.string("Optional JSON Schema URI."),
                "hostIdleTimeout": SchemaBuilder.string("Permission Host idle timeout duration or never."),
                "direct": SchemaBuilder.boolean("Run in-process instead of via Permission Host.", defaultFalse: true),
                "writeHostIdleSeconds": SchemaBuilder.integer("Legacy write host idle timeout in seconds."),
                "messages": messagesConfig,
                "calendar": calendarConfig
            ],
            additionalProperties: .bool(true)
        )
    }

    private static func scopesSchema() -> JSONValue {
        let domainRule = SchemaBuilder.object(
            properties: [
                "level": SchemaBuilder.string("Granted capability rung for the domain."),
                "accounts": SchemaBuilder.array(items: SchemaBuilder.string(), description: "Optional account aliases.")
            ],
            required: ["level"]
        )
        let scopeEntry = SchemaBuilder.object(
            properties: [
                "tokenSha256": SchemaBuilder.string("64-character lowercase SHA-256 hex digest of the Scope Token."),
                "createdAt": SchemaBuilder.string("ISO-8601 creation timestamp."),
                "domains": SchemaBuilder.object(properties: [:], additionalProperties: domainRule)
            ],
            required: ["tokenSha256", "createdAt", "domains"]
        )
        return SchemaBuilder.document(
            id: "scopes",
            title: "Cobblesmith Scope Store",
            description: "Owner-only 0600 Scope Token store at ~/.config/cobble/scopes.json.",
            properties: [
                "$schema": SchemaBuilder.string("Optional JSON Schema URI."),
                "version": SchemaBuilder.integer("Scopes schema version.", constValue: 1),
                "scopes": SchemaBuilder.object(
                    properties: [:],
                    description: "Named agent scopes keyed by scope name.",
                    additionalProperties: scopeEntry
                )
            ],
            required: ["version", "scopes"]
        )
    }

    private static func errorSchema() -> JSONValue {
        let payload = SchemaBuilder.object(
            properties: [
                "code": SchemaBuilder.string("Machine-readable error code."),
                "message": SchemaBuilder.string("Human-readable error message."),
                "missingPermission": SchemaBuilder.string(),
                "status": SchemaBuilder.string(),
                "responsibleBundle": SchemaBuilder.string(),
                "remediation": SchemaBuilder.string(),
                "retrySafe": SchemaBuilder.boolean("Whether retrying the request is safe.", defaultFalse: true),
                "hint": SchemaBuilder.string(),
                "nextCommand": SchemaBuilder.string(),
                "candidates": SchemaBuilder.array(items: SchemaBuilder.object(properties: [
                    "id": SchemaBuilder.string(),
                    "displayName": SchemaBuilder.string(),
                    "handles": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                    "local": SchemaBuilder.boolean()
                ]))
            ],
            required: ["code", "message"]
        )
        return SchemaBuilder.document(
            id: "error",
            title: "Cobblesmith Error Envelope",
            description: "Top-level error JSON emitted on fatal non-zero CLI exits.",
            properties: ["error": payload],
            required: ["error"]
        )
    }

    private static func doctorSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "healthy": SchemaBuilder.boolean("Whether all required runtime checks pass."),
                "executionMode": SchemaBuilder.string("direct or permissionHost."),
                "signing": SchemaBuilder.object(properties: [
                    "status": SchemaBuilder.string(),
                    "identifier": SchemaBuilder.string(),
                    "teamIdentifier": SchemaBuilder.string()
                ]),
                "permissions": SchemaBuilder.object(properties: [
                    "fullDiskAccess": SchemaBuilder.string(),
                    "contacts": SchemaBuilder.string(),
                    "calendars": SchemaBuilder.string(),
                    "reminders": SchemaBuilder.string(),
                    "photos": SchemaBuilder.string(),
                    "accessibility": SchemaBuilder.string()
                ]),
                "remediations": SchemaBuilder.array(
                    items: SchemaBuilder.string(),
                    description: "Actionable remediation commands when unhealthy.",
                    defaultEmpty: true
                ),
                "domains": SchemaBuilder.array(
                    items: SchemaBuilder.object(
                        properties: [
                            "id": SchemaBuilder.string(),
                            "available": SchemaBuilder.boolean()
                        ],
                        required: ["id", "available"]
                    ),
                    defaultEmpty: true
                )
            ],
            required: ["healthy", "executionMode", "signing", "permissions"]
        )
        return SchemaBuilder.envelope(
            id: "doctor",
            title: "cobble doctor Output",
            description: "Passive runtime diagnostics envelope emitted by cobble doctor.",
            item: item
        )
    }

    private static func authorizeSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "executionMode": SchemaBuilder.string(),
                "contactsPrompted": SchemaBuilder.boolean(),
                "calendarsPrompted": SchemaBuilder.boolean(),
                "remindersPrompted": SchemaBuilder.boolean(),
                "photosPrompted": SchemaBuilder.boolean(),
                "accessibilityPrompted": SchemaBuilder.boolean(),
                "before": SchemaBuilder.anyObject(),
                "after": SchemaBuilder.anyObject()
            ],
            required: [
                "executionMode", "contactsPrompted", "calendarsPrompted",
                "remindersPrompted", "photosPrompted", "accessibilityPrompted"
            ]
        )
        return SchemaBuilder.envelope(
            id: "authorize",
            title: "cobble authorize Output",
            description: "Interactive TCC authorization report.",
            item: item
        )
    }

    private static func stopHostSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "wasRunning": SchemaBuilder.boolean("Whether the Permission Host was running."),
                "pid": SchemaBuilder.integer("Process ID of the stopped Permission Host.")
            ],
            required: ["wasRunning"]
        )
        return SchemaBuilder.envelope(
            id: "stop-host",
            title: "cobble stop-host Output",
            description: "Permission Host shutdown receipt.",
            item: item
        )
    }
}

extension SchemaCatalog {
    static func scopeCreateSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "name": SchemaBuilder.string(),
                "token": SchemaBuilder.string("Raw Scope Token shown once."),
                "createdAt": SchemaBuilder.string(),
                "envHint": SchemaBuilder.string(),
                "domains": SchemaBuilder.anyObject()
            ],
            required: ["name", "token", "createdAt", "envHint", "domains"]
        )
        return SchemaBuilder.envelope(
            id: "scope.create", title: "cobble scope create Output",
            description: "Newly minted Scope Token receipt.", item: item
        )
    }

    static func scopeListSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "name": SchemaBuilder.string(),
                "createdAt": SchemaBuilder.string(),
                "domains": SchemaBuilder.anyObject()
            ],
            required: ["name", "createdAt", "domains"]
        )
        return SchemaBuilder.envelope(
            id: "scope.list", title: "cobble scope list Output",
            description: "Listed scope names and domain grants.", item: item
        )
    }

    static func scopeRevokeSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: ["name": SchemaBuilder.string(), "revoked": SchemaBuilder.boolean()],
            required: ["name", "revoked"]
        )
        return SchemaBuilder.envelope(
            id: "scope.revoke", title: "cobble scope revoke Output",
            description: "Scope revocation receipt.", item: item
        )
    }
}
