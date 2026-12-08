import Foundation
import SmithCore

package enum SchemaCatalog {
    package static let allTargets: [SchemaTargetDescriptor] =
        configAndCoreTargets + messagesTargets + calendarAndContactsTargets
        + mapsTargets + remindersTargets + photosTargets + memosAndTranscribeTargets + mailTargets
        + notesTargets + screenTargets
        + callsTargets + voicemailTargets

    private static let targetsByID: [String: SchemaTargetDescriptor] = Dictionary(
        uniqueKeysWithValues: allTargets.map { ($0.id, $0) }
    )

    package static func normalizedTarget(for components: [String]) -> String {
        components
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: ".")
    }

    package static func schema(for id: String, view: OutputView? = nil) -> JSONValue? {
        targetsByID[id]?.build(view)
    }

    // MARK: - Config, Scopes, and Core Targets

    private static var configAndCoreTargets: [SchemaTargetDescriptor] {
        [
            .init(id: "config", kind: "config", title: "Cobblesmith Configuration", build: configSchema),
            .init(id: "scopes", kind: "config", title: "Cobblesmith Scope Store", build: scopesSchema),
            .init(id: "error", kind: "envelope", title: "Cobblesmith Error Envelope", build: errorSchema),
            .init(
                id: "doctor",
                kind: "command",
                title: "cobble doctor Output",
                defaultView: .summary,
                build: doctorSchema
            ),
            .init(id: "authorize", kind: "command", title: "cobble authorize Output", build: authorizeSchema),
            .init(id: "stop-host", kind: "command", title: "cobble stop-host Output", build: stopHostSchema),
            .init(id: "scope.setup", kind: "command", title: "cobble scope setup Output", build: scopeCreateSchema),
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
                "calendar": calendarConfig,
                "mail": mailConfigSchema,
                "ml": mlConfigSchema,
                "notes": notesConfigSchema,
                "screen": screenConfigSchema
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
        let digestField: JSONValue = .object([
            "type": .string("string"),
            "pattern": .string("^[0-9a-f]{64}$"),
            "description": .string("64-character lowercase SHA-256 hex digest of the Scope Token.")
        ])
        let scopeEntry = SchemaBuilder.object(
            properties: [
                "tokenSha256": digestField,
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
        return SchemaBuilder.document(
            id: "error",
            title: "Cobblesmith Error Envelope",
            description: "Top-level error JSON emitted on fatal non-zero CLI exits.",
            properties: ["error": errorPayloadSchema(includeBuildInfo: true)],
            required: ["error"]
        )
    }

    static func errorPayloadSchema(includeBuildInfo: Bool) -> JSONValue {
        var properties: [String: JSONValue] = [
            "code": SchemaBuilder.string("Machine-readable error code."),
            "message": SchemaBuilder.string("Human-readable error message."),
            "missingPermission": SchemaBuilder.string(),
            "status": SchemaBuilder.string(),
            "responsibleBundle": SchemaBuilder.string(),
            "remediation": SchemaBuilder.string(),
            "retrySafe": SchemaBuilder.boolean("Whether retrying the request is safe."),
            "hint": SchemaBuilder.string(),
            "nextCommand": SchemaBuilder.string(),
            "candidates": SchemaBuilder.array(items: SchemaBuilder.object(properties: [
                "id": SchemaBuilder.string(),
                "displayName": SchemaBuilder.string(),
                "handles": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "title": SchemaBuilder.string(),
                "source": SchemaBuilder.string(),
                "date": SchemaBuilder.string(),
                "duration": SchemaBuilder.number(),
                "local": SchemaBuilder.boolean()
            ])),
            "newMessages": SchemaBuilder.array(items: SchemaBuilder.object(properties: [
                "id": SchemaBuilder.string(), "at": SchemaBuilder.string(),
                "sender": SchemaBuilder.string(), "text": SchemaBuilder.string()
            ]))
        ]
        if includeBuildInfo {
            properties["version"] = SchemaBuilder.string("Cobblesmith CLI version.")
            properties["commit"] = SchemaBuilder.string("Build commit identifier.")
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["code", "message"],
            additionalProperties: includeBuildInfo ? nil : .bool(false)
        )
    }

    private static func doctorSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "healthy": SchemaBuilder.boolean("Whether all required runtime checks pass."),
            "executionMode": SchemaBuilder.string(enumValues: ["direct", "permission_host"]),
            "signatureKind": SchemaBuilder.string(
                enumValues: ["local_certificate", "developer_id", "adhoc", "unsigned"]
            ),
            "permissions": SchemaBuilder.object(
                properties: [:],
                description: "Sorted map of base macOS TCC and registered domain permission states.",
                additionalProperties: SchemaBuilder.string()
            ),
            "mail": mailDiagnosticSchema,
            "notes": notesDiagnosticSchema,
            "calls": callsDiagnosticSchema,
            "voicemail": voicemailDiagnosticSchema,
            "remindersRuntimeHealth": remindersRuntimeHealthSchema(view: view),
            "phoneNumberMetadataReady": SchemaBuilder.boolean(),
            "ml": mlRuntimeDiagnosticSchema,
            "orphanedMessagesPids": SchemaBuilder.array(items: SchemaBuilder.integer(), defaultEmpty: true),
            "version": SchemaBuilder.string(),
            "commit": SchemaBuilder.string(),
            "remediations": SchemaBuilder.array(
                items: SchemaBuilder.string(),
                description: "Actionable remediation commands when unhealthy.",
                defaultEmpty: true
            )
        ]
        if view == .full {
            properties["signingIdentity"] = SchemaBuilder.string("Signing certificate common name when present.")
            properties["bundleIdentifier"] = SchemaBuilder.string()
            properties["appBundlePath"] = SchemaBuilder.string()
            properties["entitlements"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
            properties["bundledSkills"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
        }
        return SchemaBuilder.singletonResponse(
            id: "doctor",
            title: "cobble doctor Output",
            description: "Passive runtime diagnostics singleton emitted by cobble doctor.",
            properties: properties,
            required: [
                "healthy", "executionMode", "signatureKind", "permissions",
                "phoneNumberMetadataReady", "ml", "version", "commit"
            ],
            additionalProperties: .bool(true)
        )
    }

    private static func authorizeSchema() -> JSONValue {
        let permissionMap = SchemaBuilder.object(properties: [:], additionalProperties: SchemaBuilder.string())
        return SchemaBuilder.singletonResponse(
            id: "authorize",
            title: "cobble authorize Output",
            description: "Interactive TCC authorization report singleton.",
            properties: [
                "ok": SchemaBuilder.boolean(
                    "Whether authorization finished with no manual steps and no denied or restricted grants."
                ),
                "permissions": permissionMap,
                "newlyGranted": SchemaBuilder.array(
                    items: SchemaBuilder.string(),
                    description: "Permissions newly granted during this authorization run.",
                    defaultEmpty: true
                ),
                "prompted": SchemaBuilder.array(
                    items: SchemaBuilder.string(),
                    description: "Domains prompted interactively during this authorization run.",
                    defaultEmpty: true
                ),
                "manualSteps": SchemaBuilder.array(
                    items: SchemaBuilder.string(),
                    description: "Remaining manual System Settings steps.",
                    defaultEmpty: true
                )
            ],
            required: ["ok", "permissions"],
            additionalProperties: .bool(false)
        )
    }

}

extension SchemaCatalog {
    private static func stopHostSchema() -> JSONValue {
        SchemaBuilder.singletonResponse(
            id: "stop-host",
            title: "cobble stop-host Output",
            description: "Permission Host shutdown receipt singleton.",
            properties: [
                "stopped": SchemaBuilder.boolean("Whether the Permission Host is stopped."),
                "wasRunning": SchemaBuilder.boolean("Whether the Permission Host was running."),
                "hint": SchemaBuilder.string("Explanation when the Permission Host was already stopped.")
            ],
            required: ["stopped", "wasRunning"],
            additionalProperties: .bool(false)
        )
    }
}
