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
            let defaultView: OutputView = (verb == "get" || verb == "export") ? .full : .summary
            return SchemaTargetDescriptor(
                id: "reminders.\(verb)",
                kind: "command",
                title: "cobble reminders \(verb) Output",
                defaultView: defaultView,
                build: { view in remindersSchema(verb: verb, view: view) }
            )
        }
    }

    private static func remindersSchema(verb: String, view: OutputView) -> JSONValue {
        let readVerbs: Set<String> = [
            "today", "tomorrow", "week", "upcoming", "overdue", "now", "due",
            "list", "get", "search", "lists", "groups", "sections", "tags",
            "smart-lists", "templates", "deleted", "sharees", "export"
        ]
        let extras: [String: JSONValue] = readVerbs.contains(verb) ? remindersOutcomeExtras() : [:]
        return SchemaBuilder.listResponse(
            id: "reminders.\(verb)",
            title: "cobble reminders \(verb) Output",
            description: "Reminders response for cobble reminders \(verb).",
            outcomeExtras: extras,
            item: remindersItemSchema(verb: verb, view: view)
        )
    }

    private static func remindersOutcomeExtras() -> [String: JSONValue] {
        [
            "fidelity": SchemaBuilder.string(
                "Non-default read fidelity.", enumValues: ["eventkit_limited", "reminderkit_deleted"]
            ),
            "storesSkipped": SchemaBuilder.array(
                items: SchemaBuilder.string(), description: "Unreadable SQLite store filenames.", defaultEmpty: true
            ),
            "window": SchemaBuilder.object(
                properties: [
                    "kind": SchemaBuilder.string(), "start": SchemaBuilder.string(), "end": SchemaBuilder.string()
                ],
                required: ["kind"], additionalProperties: .bool(false)
            )
        ]
    }

    private static func remindersItemSchema(verb: String, view: OutputView) -> JSONValue {
        let recordVerbs: Set<String> = [
            "today", "tomorrow", "week", "upcoming", "overdue", "now", "due", "list", "get", "search", "export"
        ]
        if recordVerbs.contains(verb) { return reminderRecordSchema(view: view) }
        if verb == "smart-lists" { return reminderSmartListSchema(view: view) }
        if verb == "templates" { return reminderTemplateSchema(view: view) }
        let staticSchemas: [String: () -> JSONValue] = [
            "lists": reminderListSchema, "groups": reminderGroupSchema, "sections": reminderSectionSchema,
            "tags": reminderTagSchema, "deleted": reminderDeletedSchema, "sharees": reminderShareeSchema,
            "reap-smoke": reminderReapSmokeSchema
        ]
        return staticSchemas[verb]?() ?? reminderWriteReceiptSchema()
    }

    private static func reminderListSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "account": SchemaBuilder.string(),
            "accountId": SchemaBuilder.string(), "groupId": SchemaBuilder.string(),
            "groupTitle": SchemaBuilder.string(), "color": SchemaBuilder.string(), "emblem": SchemaBuilder.string(),
            "pinned": SchemaBuilder.boolean(defaultFalse: true), "shared": SchemaBuilder.boolean(defaultFalse: true),
            "openCount": SchemaBuilder.integer(), "completedCount": SchemaBuilder.integer(),
            "sections": SchemaBuilder.array(items: reminderSectionSchema(), defaultEmpty: true)
        ], required: ["id", "title", "openCount", "completedCount"], additionalProperties: .bool(false))
    }

    private static func reminderGroupSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "account": SchemaBuilder.string(),
            "accountId": SchemaBuilder.string(),
            "childListIds": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "childListTitles": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "openCount": SchemaBuilder.integer()
        ], required: ["id", "title", "openCount"], additionalProperties: .bool(false))
    }

    private static func reminderTagSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "name": SchemaBuilder.string(), "openCount": SchemaBuilder.integer(), "totalCount": SchemaBuilder.integer()
        ], required: ["name", "openCount", "totalCount"], additionalProperties: .bool(false))
    }

    private static func reminderSmartListSchema(view: OutputView) -> JSONValue {
        var props: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "kind": SchemaBuilder.string(),
            "smartListType": SchemaBuilder.string(), "account": SchemaBuilder.string(),
            "color": SchemaBuilder.string(), "emblem": SchemaBuilder.string(),
            "pinned": SchemaBuilder.boolean(defaultFalse: true), "filterSummary": SchemaBuilder.string()
        ]
        if view == .full { props["filterEncoding"] = SchemaBuilder.string() }
        return SchemaBuilder.object(
            properties: props, required: ["id", "title", "kind", "smartListType"], additionalProperties: .bool(false)
        )
    }

    private static func reminderTemplateSchema(view: OutputView) -> JSONValue {
        var props: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "account": SchemaBuilder.string(),
            "color": SchemaBuilder.string(), "emblem": SchemaBuilder.string(),
            "sectionCount": SchemaBuilder.integer(), "itemCount": SchemaBuilder.integer()
        ]
        if view == .full {
            props["sections"] = SchemaBuilder.array(items: reminderSectionSchema(), defaultEmpty: true)
            props["itemTitles"] = SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true)
        }
        return SchemaBuilder.object(
            properties: props, required: ["id", "title", "sectionCount", "itemCount"],
            additionalProperties: .bool(false)
        )
    }

    private static func reminderDeletedSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "listId": SchemaBuilder.string(),
            "listTitle": SchemaBuilder.string(), "account": SchemaBuilder.string(), "parentId": SchemaBuilder.string(),
            "subtaskCount": SchemaBuilder.integer(), "deletionDate": SchemaBuilder.string()
        ], required: ["id", "title", "subtaskCount"], additionalProperties: .bool(false))
    }

    private static func reminderShareeSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "id": SchemaBuilder.string(), "name": SchemaBuilder.string(), "address": SchemaBuilder.string(),
            "status": SchemaBuilder.integer(), "accessLevel": SchemaBuilder.integer(),
            "currentUser": SchemaBuilder.boolean(defaultFalse: true)
        ], required: ["id", "name"], additionalProperties: .bool(false))
    }

    private static func reminderReapSmokeSchema() -> JSONValue {
        SchemaBuilder.object(properties: [
            "prefix": SchemaBuilder.string(),
            "templatesRemoved": SchemaBuilder.array(items: SchemaBuilder.string()),
            "smartListsRemoved": SchemaBuilder.array(items: SchemaBuilder.string()),
            "listsRemoved": SchemaBuilder.array(items: SchemaBuilder.string()),
            "groupsRemoved": SchemaBuilder.array(items: SchemaBuilder.string())
        ], required: ["prefix", "templatesRemoved", "smartListsRemoved", "listsRemoved", "groupsRemoved"],
           additionalProperties: .bool(false))
    }

    private static func reminderSectionSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(), "title": SchemaBuilder.string(), "listId": SchemaBuilder.string()
            ],
            required: ["id", "title"], additionalProperties: .bool(false)
        )
    }

    private static func reminderRecordSchema(view: OutputView) -> JSONValue {
        var props: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
            "listId": SchemaBuilder.string(), "listTitle": SchemaBuilder.string(),
            "account": SchemaBuilder.string(), "section": reminderSectionSchema(),
            "parentId": SchemaBuilder.string(), "parentTitle": SchemaBuilder.string(),
            "completed": SchemaBuilder.boolean(defaultFalse: true), "dueDate": SchemaBuilder.string(),
            "allDay": SchemaBuilder.boolean(defaultFalse: true),
            "priority": SchemaBuilder.string(enumValues: ["low", "medium", "high"]),
            "flagged": SchemaBuilder.boolean(defaultFalse: true),
            "urgent": SchemaBuilder.boolean(defaultFalse: true),
            "notes": SchemaBuilder.string(), "notesTruncated": SchemaBuilder.boolean(defaultFalse: true),
            "tags": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "openSubtaskCount": SchemaBuilder.integer()
        ]
        if view == .full {
            for (key, value) in reminderFullOnlyProperties() { props[key] = value }
        }
        return SchemaBuilder.object(
            properties: props, required: ["id", "title", "listId", "listTitle"],
            additionalProperties: .bool(false)
        )
    }

    private static func reminderFullOnlyProperties() -> [String: JSONValue] {
        [
            "completionDate": SchemaBuilder.string(), "startDate": SchemaBuilder.string(),
            "url": SchemaBuilder.string(),
            "richLinks": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "subtasks": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
            "earlyReminders": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
            "alarms": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
            "recurrence": SchemaBuilder.anyObject(),
            "messagingHandles": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
            "assignment": SchemaBuilder.anyObject(),
            "attachments": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
            "deepLink": SchemaBuilder.string()
        ]
    }

    private static func reminderWriteReceiptSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "action": SchemaBuilder.string(), "status": SchemaBuilder.string(),
                "id": SchemaBuilder.string(), "previousId": SchemaBuilder.string(),
                "title": SchemaBuilder.string(), "listId": SchemaBuilder.string(),
                "listTitle": SchemaBuilder.string(), "account": SchemaBuilder.string(),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true),
                "deleted": SchemaBuilder.boolean(), "retrySafe": SchemaBuilder.boolean(),
                "moveMethod": SchemaBuilder.string(),
                "orderedIds": SchemaBuilder.array(items: SchemaBuilder.string()),
                "subtaskIdMap": SchemaBuilder.anyObject(),
                "due": SchemaBuilder.string(), "dueWeekday": SchemaBuilder.string(),
                "start": SchemaBuilder.string(), "startWeekday": SchemaBuilder.string(),
                "committedFields": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "failedFields": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "changes": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
                "reminder": reminderRecordSchema(view: .full),
                "warning": SchemaBuilder.string(), "hint": SchemaBuilder.string(),
                "nextCommand": SchemaBuilder.string(),
                "error": SchemaBuilder.object(
                    properties: ["code": SchemaBuilder.string(), "message": SchemaBuilder.string()],
                    required: ["code", "message"], additionalProperties: .bool(false)
                )
            ],
            required: ["action", "status"], additionalProperties: .bool(false)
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
