import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Messages Targets

    static var messagesTargets: [SchemaTargetDescriptor] {
        let readVerbs = ["unread", "recent", "owe", "thread", "search", "list"]
        let writeVerbs = [
            "send", "new", "reply", "react", "unreact", "edit", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway"
        ]
        let reads = readVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "messages.\(verb)",
                kind: "command",
                title: "cobble messages \(verb) Output",
                build: { messagesReadSchema(verb: verb) }
            )
        }
        let writes = writeVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "messages.\(verb)",
                kind: "command",
                title: "cobble messages \(verb) Output",
                build: { messagesWriteSchema(verb: verb) }
            )
        }
        let watch = SchemaTargetDescriptor(
            id: "messages.watch",
            kind: "stream",
            title: "cobble messages watch Frame",
            build: messagesWatchFrameSchema
        )
        return reads + writes + [watch]
    }

    private static func messagesReadSchema(verb: String) -> JSONValue {
        let turn = SchemaBuilder.object(
            properties: [
                "sender": SchemaBuilder.string(),
                "at": SchemaBuilder.string(),
                "messages": SchemaBuilder.array(items: SchemaBuilder.object(
                    properties: [
                        "id": SchemaBuilder.string(),
                        "at": SchemaBuilder.string(),
                        "sender": SchemaBuilder.string(),
                        "text": SchemaBuilder.string(),
                        "isDeleted": SchemaBuilder.boolean(defaultFalse: true)
                    ],
                    required: ["id", "at"]
                ))
            ],
            required: ["sender", "at", "messages"]
        )
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string("Conversation GUID."),
                "type": SchemaBuilder.string("dm or group."),
                "title": SchemaBuilder.string(),
                "unread": SchemaBuilder.boolean(defaultFalse: true),
                "unreadCount": SchemaBuilder.integer(),
                "markedUnread": SchemaBuilder.boolean(defaultFalse: true),
                "reactionOnly": SchemaBuilder.boolean(defaultFalse: true),
                "automated": SchemaBuilder.boolean(defaultFalse: true),
                "windowEmpty": SchemaBuilder.boolean(defaultFalse: true),
                "participants": SchemaBuilder.array(items: SchemaBuilder.object(
                    properties: [
                        "handle": SchemaBuilder.string(),
                        "name": SchemaBuilder.string(),
                        "isSelf": SchemaBuilder.boolean(defaultFalse: true)
                    ],
                    required: ["handle"]
                ), defaultEmpty: true),
                "turns": SchemaBuilder.array(items: turn)
            ],
            required: ["id", "type", "turns"]
        )
        return SchemaBuilder.envelope(
            id: "messages.\(verb)",
            title: "cobble messages \(verb) Output",
            description: "Messages read envelope for cobble messages \(verb).",
            item: item
        )
    }

    private static func messagesWriteSchema(verb: String) -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "conversationId": SchemaBuilder.string(),
                "status": SchemaBuilder.string(),
                "messageId": SchemaBuilder.string(),
                "markedRead": SchemaBuilder.boolean(),
                "retrySafe": SchemaBuilder.boolean(),
                "created": SchemaBuilder.boolean(),
                "wasRunning": SchemaBuilder.boolean(),
                "warning": SchemaBuilder.string(),
                "hint": SchemaBuilder.string(),
                "nextCommand": SchemaBuilder.string()
            ],
            required: ["status"]
        )
        return SchemaBuilder.envelope(
            id: "messages.\(verb)",
            title: "cobble messages \(verb) Output",
            description: "Write receipt envelope for cobble messages \(verb).",
            item: item
        )
    }

    private static func messagesWatchFrameSchema() -> JSONValue {
        SchemaBuilder.document(
            id: "messages.watch",
            title: "cobble messages watch Frame",
            description: "NDJSON event frame emitted by cobble messages watch.",
            properties: [
                "type": SchemaBuilder.string(),
                "at": SchemaBuilder.string(),
                "conversationId": SchemaBuilder.string(),
                "unread": SchemaBuilder.boolean(),
                "muted": SchemaBuilder.boolean(),
                "pinned": SchemaBuilder.boolean()
            ],
            required: ["type", "at"]
        )
    }

    // MARK: - Calendar and Contacts Targets

    static var calendarAndContactsTargets: [SchemaTargetDescriptor] {
        let calendarVerbs = ["list", "events", "get", "search", "create", "update", "delete"]
        let contactsVerbs = ["search", "get", "list", "duplicates", "create", "update", "delete"]
        let calendar = calendarVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "calendar.\(verb)",
                kind: "command",
                title: "cobble calendar \(verb) Output",
                build: { calendarSchema(verb: verb) }
            )
        }
        let contacts = contactsVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "contacts.\(verb)",
                kind: "command",
                title: "cobble contacts \(verb) Output",
                build: { contactsSchema(verb: verb) }
            )
        }
        return calendar + contacts
    }

    private static func calendarSchema(verb: String) -> JSONValue {
        let meta = SchemaBuilder.object(
            properties: [
                "command": SchemaBuilder.string(),
                "calendarsRead": SchemaBuilder.array(items: SchemaBuilder.string()),
                "calendarsSkipped": SchemaBuilder.array(items: SchemaBuilder.string()),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["command", "calendarsRead", "calendarsSkipped"]
        )
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "complete": SchemaBuilder.boolean(),
                "writable": SchemaBuilder.boolean(),
                "deleted": SchemaBuilder.boolean()
            ],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "calendar.\(verb)",
            title: "cobble calendar \(verb) Output",
            description: "Calendar response envelope for cobble calendar \(verb).",
            meta: meta,
            item: item
        )
    }

    private static func contactsSchema(verb: String) -> JSONValue {
        let meta = SchemaBuilder.object(
            properties: [
                "command": SchemaBuilder.string(),
                "truncated": SchemaBuilder.boolean(),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["command"]
        )
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "displayName": SchemaBuilder.string(),
                "deleted": SchemaBuilder.boolean(),
                "changedFields": SchemaBuilder.array(items: SchemaBuilder.string())
            ],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.envelope(
            id: "contacts.\(verb)",
            title: "cobble contacts \(verb) Output",
            description: "Contacts response envelope for cobble contacts \(verb).",
            meta: meta,
            item: item
        )
    }

    // MARK: - Reminders, Photos, Memos, and Transcribe Targets

    static var remindersTargets: [SchemaTargetDescriptor] {
        let verbs = [
            "today", "tomorrow", "week", "overdue", "list", "get", "search",
            "lists", "groups", "sections", "tags", "smart-lists", "templates",
            "deleted", "sharees", "export", "create", "update", "complete", "delete", "reap-smoke"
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
            required: ["command"]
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
            "libraries", "query", "get", "albums", "people", "duplicates", "large",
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
            required: ["command"]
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
            required: ["file"]
        )
        return SchemaBuilder.envelope(
            id: "transcribe",
            title: "cobble transcribe Output",
            description: "On-device transcription response envelope.",
            item: item
        )
    }
}
