import Foundation
import SmithCore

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
        return SchemaBuilder.listResponse(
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
        return SchemaBuilder.listResponse(
            id: "scope.list", title: "cobble scope list Output",
            description: "Listed scope names and domain grants.", item: item
        )
    }

    static func scopeRevokeSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: ["name": SchemaBuilder.string(), "revoked": SchemaBuilder.boolean()],
            required: ["name", "revoked"]
        )
        return SchemaBuilder.listResponse(
            id: "scope.revoke", title: "cobble scope revoke Output",
            description: "Scope revocation receipt.", item: item
        )
    }

    // MARK: - Reminders, Photos, Memos, and Transcribe Targets

    static var remindersTargets: [SchemaTargetDescriptor] {
        let verbs = [
            "today", "tomorrow", "week", "upcoming", "overdue", "now", "due",
            "list", "get", "search", "lists", "groups", "sections", "tags",
            "smart-lists", "templates", "deleted", "sharees", "export",
            "create", "update", "complete", "uncomplete", "delete", "move", "reorder",
            "list-create", "list-update", "list-delete", "list-pin", "list-unpin",
            "section-create", "section-rename", "section-delete", "section-reorder",
            "group-create", "group-update", "group-reorder", "group-delete",
            "smart-list.create", "smart-list.update", "smart-list.delete", "smart-list.pin", "smart-list.unpin",
            "template.create", "template.apply", "template.delete",
            "restore", "reap-smoke"
        ]
        return verbs.map { verb in
            SchemaTargetDescriptor(
                id: "reminders.\(verb)",
                kind: "command",
                title: "cobble reminders \(verb) Output",
                build: { remindersSchema(verb: verb) }
            )
        }
    }

    private static func remindersSchema(verb: String) -> JSONValue {
        let meta = SchemaBuilder.object(
            properties: [
                "command": SchemaBuilder.string(),
                "partial": SchemaBuilder.boolean(),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["command"],
            additionalProperties: .bool(true)
        )
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "completed": SchemaBuilder.boolean(),
                "flagged": SchemaBuilder.boolean(),
                "subtasks": SchemaBuilder.array(items: SchemaBuilder.anyObject())
            ],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "reminders.\(verb)",
            title: "cobble reminders \(verb) Output",
            description: "Reminders response envelope for cobble reminders \(verb).",
            meta: meta,
            item: item
        )
    }

    static var photosTargets: [SchemaTargetDescriptor] {
        let verbs = [
            "libraries", "query", "get", "albums", "people", "duplicates",
            "export", "import", "edit", "album.create", "album.add", "album.remove"
        ]
        return verbs.map { verb in
            SchemaTargetDescriptor(
                id: "photos.\(verb)",
                kind: "command",
                title: "cobble photos \(verb) Output",
                build: { photosSchema(verb: verb) }
            )
        }
    }

    private static func photosSchema(verb: String) -> JSONValue {
        let meta = SchemaBuilder.object(
            properties: [
                "command": SchemaBuilder.string(),
                "libraryPath": SchemaBuilder.string(),
                "isSystemLibrary": SchemaBuilder.boolean(),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean()
            ],
            required: ["command"],
            additionalProperties: .bool(true)
        )
        let item = SchemaBuilder.object(
            properties: ["id": SchemaBuilder.string()],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "photos.\(verb)",
            title: "cobble photos \(verb) Output",
            description: "Photos response envelope for cobble photos \(verb).",
            meta: meta,
            item: item
        )
    }

    static var memosAndTranscribeTargets: [SchemaTargetDescriptor] {
        let memosVerbs = ["list", "search", "transcript", "export"]
        let memos = memosVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "memos.\(verb)",
                kind: "command",
                title: "cobble memos \(verb) Output",
                build: { memosSchema(verb: verb) }
            )
        }
        let transcribe = SchemaTargetDescriptor(
            id: "transcribe",
            kind: "command",
            title: "cobble transcribe Output",
            build: transcribeSchema
        )
        return memos + [transcribe]
    }

    private static func memosSchema(verb: String) -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "local": SchemaBuilder.boolean(),
                "text": SchemaBuilder.string(),
                "segments": SchemaBuilder.array(items: SchemaBuilder.anyObject())
            ],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "memos.\(verb)",
            title: "cobble memos \(verb) Output",
            description: "Voice Memos response envelope for cobble memos \(verb).",
            item: item
        )
    }

    private static func transcribeSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "file": SchemaBuilder.string(),
                "memoId": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "text": SchemaBuilder.string(),
                "duration": SchemaBuilder.number(),
                "characters": SchemaBuilder.integer(),
                "segments": SchemaBuilder.array(items: SchemaBuilder.anyObject()),
                "words": SchemaBuilder.array(items: SchemaBuilder.anyObject())
            ],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "transcribe",
            title: "cobble transcribe Output",
            description: "On-device transcription response envelope.",
            item: item
        )
    }
}
