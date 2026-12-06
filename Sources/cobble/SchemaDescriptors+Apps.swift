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
                defaultView: verb == "get" ? .full : .summary,
                build: { photosSchema(verb: verb, view: $0) }
            )
        }
    }

    private static func photosSchema(verb: String, view: OutputView) -> JSONValue {
        var extras: [String: JSONValue] = [
            "libraryPath": SchemaBuilder.string("Emitted only for an explicit non-system --library.")
        ]
        if verb == "duplicates" {
            extras["totalReclaimableBytes"] = SchemaBuilder.integer("Estimated bytes reclaimable across all groups.")
        }
        return SchemaBuilder.listResponse(
            id: "photos.\(verb)",
            title: "cobble photos \(verb) Output",
            description: "Photos list response for cobble photos \(verb) (\(view.rawValue) view).",
            outcomeExtras: extras,
            item: photosItemSchema(verb: verb, view: view)
        )
    }

    private static func photosItemSchema(verb: String, view: OutputView) -> JSONValue {
        switch verb {
        case "libraries":
            return SchemaBuilder.object(
                properties: [
                    "path": SchemaBuilder.string(), "name": SchemaBuilder.string(),
                    "isSystemLibrary": SchemaBuilder.boolean(), "exists": SchemaBuilder.boolean(),
                    "modelVersion": SchemaBuilder.integer(),
                    "sources": SchemaBuilder.array(items: SchemaBuilder.string())
                ],
                required: ["path", "name", "isSystemLibrary", "exists", "sources"],
                additionalProperties: .bool(false)
            )
        case "query":
            return photoAssetSchema(view: view)
        case "albums":
            var properties: [String: JSONValue] = [
                "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
                "kind": SchemaBuilder.string(enumValues: ["user", "shared"]),
                "path": SchemaBuilder.string(), "assetCount": SchemaBuilder.integer(),
                "startDate": SchemaBuilder.string(), "endDate": SchemaBuilder.string(),
                "owner": SchemaBuilder.string(), "commentCount": SchemaBuilder.integer(),
                "likeCount": SchemaBuilder.integer()
            ]
            if view == .full {
                properties["folderPath"] = SchemaBuilder.string()
                properties["participants"] = SchemaBuilder.array(items: SchemaBuilder.anyObject())
            }
            return SchemaBuilder.object(
                properties: properties,
                required: ["id", "title", "kind", "path", "assetCount"],
                additionalProperties: .bool(false)
            )
        case "duplicates":
            return SchemaBuilder.object(
                properties: [
                    "keeper": photoAssetSchema(view: view),
                    "extras": SchemaBuilder.array(items: photoAssetSchema(view: view)),
                    "matchKind": SchemaBuilder.string(enumValues: ["exact", "sha256", "perceptual"]),
                    "bytesPerCopy": SchemaBuilder.integer(), "reclaimableBytes": SchemaBuilder.integer()
                ],
                required: ["keeper", "extras", "matchKind", "bytesPerCopy", "reclaimableBytes"],
                additionalProperties: .bool(false)
            )
        default:
            return SchemaBuilder.object(
                properties: ["id": SchemaBuilder.string()],
                additionalProperties: .bool(true)
            )
        }
    }

    private static func photoAssetSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "filename": SchemaBuilder.string(),
            "originalFilename": SchemaBuilder.string("Omitted when equal to filename."),
            "mediaKind": SchemaBuilder.string(),
            "subtypes": SchemaBuilder.array(items: SchemaBuilder.string()),
            "creationDate": SchemaBuilder.string(), "width": SchemaBuilder.integer(),
            "height": SchemaBuilder.integer(), "duration": SchemaBuilder.number(),
            "title": SchemaBuilder.string(), "caption": SchemaBuilder.string(),
            "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
            "isEdited": SchemaBuilder.boolean(defaultFalse: true),
            "isBurst": SchemaBuilder.boolean(defaultFalse: true),
            "scope": .object([
                "type": .string("string"),
                "enum": .array(["personal", "shared_album", "syndicated"].map(JSONValue.string)),
                "default": .string("personal")
            ]),
            "originalFileSize": SchemaBuilder.integer()
        ]
        if view == .full {
            properties["uti"] = SchemaBuilder.string()
            properties["keywords"] = SchemaBuilder.array(items: SchemaBuilder.string())
            properties["rating"] = SchemaBuilder.integer()
            properties["isHidden"] = SchemaBuilder.boolean(defaultFalse: true)
            properties["burstCount"] = SchemaBuilder.integer()
            properties["location"] = SchemaBuilder.object(
                properties: ["latitude": SchemaBuilder.number(), "longitude": SchemaBuilder.number()],
                required: ["latitude", "longitude"]
            )
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["id", "filename", "mediaKind"],
            additionalProperties: .bool(false)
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
