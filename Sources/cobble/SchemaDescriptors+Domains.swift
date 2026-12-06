import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Messages Targets

    static var messagesTargets: [SchemaTargetDescriptor] {
        let writeVerbs = [
            "send", "new", "reply", "react", "unreact", "edit", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway"
        ]
        let reads = ["unread", "recent", "owe", "thread"].map { verb in
            SchemaTargetDescriptor(
                id: "messages.\(verb)",
                kind: "command",
                title: "cobble messages \(verb) Output",
                defaultView: verb == "thread" ? .full : .summary,
                build: { messagesReadSchema(verb: verb, view: $0) }
            )
        }
        let searchAndWho = [
            SchemaTargetDescriptor(
                id: "messages.search",
                kind: "command",
                title: "cobble messages search Output",
                defaultView: .summary,
                build: messagesSearchSchema
            ),
            SchemaTargetDescriptor(
                id: "messages.who",
                kind: "command",
                title: "cobble messages who Output",
                defaultView: .summary,
                build: messagesWhoSchema
            )
        ]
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
        return reads + searchAndWho + writes + [watch]
    }

    private static var messagesOutcomeExtras: [String: JSONValue] {
        [
            "automatedHidden": SchemaBuilder.integer("Automated Conversations hidden (emitted only when above 0)."),
            "contactsAccess": SchemaBuilder.string("Contacts access when not granted (omitted when granted).")
        ]
    }

    private static func messageAttachmentSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(),
            "type": SchemaBuilder.string(),
            "fileName": SchemaBuilder.string(),
            "voiceNote": SchemaBuilder.boolean(defaultFalse: true),
            "loading": SchemaBuilder.boolean(defaultFalse: true)
        ]
        if view == .full {
            properties["path"] = SchemaBuilder.string("Local file path.")
            properties["mime"] = SchemaBuilder.string()
            properties["fileSize"] = SchemaBuilder.integer()
        }
        return SchemaBuilder.object(properties: properties, required: ["id", "type"])
    }

    private static var reactionGroupSchema: JSONValue {
        SchemaBuilder.object(
            properties: [
                "count": SchemaBuilder.integer(),
                "emoji": SchemaBuilder.string(),
                "senders": SchemaBuilder.array(items: SchemaBuilder.string("Sender name, or Handle when unnamed."))
            ],
            required: ["count", "emoji", "senders"]
        )
    }

    private static func messageItemSchema(view: OutputView) -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "at": SchemaBuilder.string(),
                "from": participantItemSchema,
                "text": SchemaBuilder.string(),
                "threadRootId": SchemaBuilder.string(),
                "editedAt": SchemaBuilder.string(),
                "isDeleted": SchemaBuilder.boolean(defaultFalse: true),
                "attachments": SchemaBuilder.array(items: messageAttachmentSchema(view: view), defaultEmpty: true),
                "reactions": SchemaBuilder.array(items: reactionGroupSchema, defaultEmpty: true)
            ],
            required: ["id", "at"]
        )
    }

    private static var participantItemSchema: JSONValue {
        SchemaBuilder.object(
            properties: [
                "handle": SchemaBuilder.string(),
                "name": SchemaBuilder.string(),
                "isSelf": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["handle"]
        )
    }

    private static func participantsProperty(view: OutputView) -> [String: JSONValue] {
        view == .full
            ? ["participants": SchemaBuilder.array(items: participantItemSchema, description: "Every member.")]
            : [:]
    }

    private static func messagesReadSchema(verb: String, view: OutputView) -> JSONValue {
        let turn = SchemaBuilder.object(
            properties: [
                "from": participantItemSchema,
                "messages": SchemaBuilder.array(items: messageItemSchema(view: view))
            ],
            required: ["from", "messages"]
        )
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string("Conversation GUID."),
            "type": SchemaBuilder.string("single or group."),
            "title": SchemaBuilder.string("Real custom title only."),
            "label": SchemaBuilder.string("Derived name list for an untitled group."),
            "participantCount": SchemaBuilder.integer("Members including self."),
            "latestMessageId": SchemaBuilder.string("Newest Message ID, ready for reply, react, or --expect-latest."),
            "unread": SchemaBuilder.boolean(defaultFalse: true),
            "unreadCount": SchemaBuilder.integer(),
            "markedUnread": SchemaBuilder.boolean(defaultFalse: true),
            "reactionOnly": SchemaBuilder.boolean(defaultFalse: true),
            "automated": SchemaBuilder.boolean(defaultFalse: true),
            "windowEmpty": SchemaBuilder.boolean(defaultFalse: true),
            "turns": SchemaBuilder.array(items: turn),
            "error": SchemaBuilder.anyObject()
        ]
        properties.merge(participantsProperty(view: view)) { $1 }
        let item = SchemaBuilder.object(properties: properties, required: ["id", "type", "participantCount", "turns"])
        return SchemaBuilder.listResponse(
            id: "messages.\(verb)",
            title: "cobble messages \(verb) Output",
            description: "Messages read response for cobble messages \(verb) (\(view.rawValue) view).",
            outcomeExtras: messagesOutcomeExtras,
            item: item
        )
    }

    private static func messagesSearchSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "conversationId": SchemaBuilder.string(),
            "conversationTitle": SchemaBuilder.string(),
            "message": messageItemSchema(view: view)
        ]
        properties.merge(participantsProperty(view: view)) { $1 }
        let item = SchemaBuilder.object(properties: properties, required: ["conversationId", "message"])
        return SchemaBuilder.listResponse(
            id: "messages.search",
            title: "cobble messages search Output",
            description: "Matching Message hits returned by cobble messages search (\(view.rawValue) view).",
            outcomeExtras: messagesOutcomeExtras,
            item: item
        )
    }

    private static func messagesWhoSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(),
            "type": SchemaBuilder.string(),
            "title": SchemaBuilder.string(),
            "label": SchemaBuilder.string("Derived name list for an untitled group."),
            "participantCount": SchemaBuilder.integer("Members including self."),
            "lastMessageAt": SchemaBuilder.string(),
            "unread": SchemaBuilder.boolean(defaultFalse: true),
            "error": SchemaBuilder.anyObject()
        ]
        properties.merge(participantsProperty(view: view)) { $1 }
        let item = SchemaBuilder.object(properties: properties, required: ["id", "type", "participantCount"])
        return SchemaBuilder.listResponse(
            id: "messages.who",
            title: "cobble messages who Output",
            description: "Conversation summaries matching a Contact Card or Handle (\(view.rawValue) view).",
            outcomeExtras: messagesOutcomeExtras,
            item: item
        )
    }

    private static func messagesWriteSchema(verb: String) -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "conversationId": SchemaBuilder.string(),
                "status": SchemaBuilder.string(),
                "sentMessageId": SchemaBuilder.string(),
                "targetMessageId": SchemaBuilder.string(),
                "threadRootId": SchemaBuilder.string(),
                "markedRead": SchemaBuilder.boolean("Kept when false: the unread badge was not cleared."),
                "retrySafe": SchemaBuilder.boolean("Kept when false: do not retry blindly."),
                "created": SchemaBuilder.boolean("Kept when false: an existing Conversation was used."),
                "warning": SchemaBuilder.string(),
                "hint": SchemaBuilder.string(),
                "nextCommand": SchemaBuilder.string(),
                "itemKind": SchemaBuilder.string(),
                "error": SchemaBuilder.anyObject(),
                "candidates": SchemaBuilder.array(items: SchemaBuilder.anyObject())
            ],
            required: ["status"],
            additionalProperties: .bool(true)
        )
        return SchemaBuilder.listResponse(
            id: "messages.\(verb)",
            title: "cobble messages \(verb) Output",
            description: "Write receipts for cobble messages \(verb); "
                + "exit 5 with results when any receipt is uncertain or failed.",
            item: item
        )
    }

    private static func messagesWatchFrameSchema() -> JSONValue {
        let reaction = SchemaBuilder.object(
            properties: ["emoji": SchemaBuilder.string(), "sender": participantItemSchema],
            required: ["emoji", "sender"]
        )
        return SchemaBuilder.document(
            id: "messages.watch",
            title: "cobble messages watch Frame",
            description: "NDJSON event frame emitted by cobble messages watch.",
            properties: [
                "type": SchemaBuilder.string(enumValues: [
                    "ready", "message.upserted", "message.updated", "message.deleted",
                    "reaction.upserted", "reaction.deleted",
                    "conversation.updated", "conversation.deleted", "warning"
                ]),
                "timestamp": SchemaBuilder.string("ISO-8601 event timestamp."),
                "conversationId": SchemaBuilder.string(),
                "rowId": SchemaBuilder.integer(),
                "highWaterRowId": SchemaBuilder.integer(),
                "contactsAccess": SchemaBuilder.string(),
                "code": SchemaBuilder.string(),
                "messageId": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "unread": SchemaBuilder.boolean("Kept when false on conversation.updated."),
                "muted": SchemaBuilder.boolean("Kept when false on conversation.updated."),
                "pinned": SchemaBuilder.boolean("Kept when false on conversation.updated."),
                "message": .object(["description": .string(
                    "Message item on message.upserted/updated (id, at, from, text, reactions, attachments); "
                        + "explanation text on warning."
                )]),
                "reaction": reaction,
                "participants": SchemaBuilder.array(
                    items: participantItemSchema, description: "Only on conversation.updated."
                )
            ],
            required: ["type", "timestamp"],
            additionalProperties: .bool(true)
        )
    }

    // MARK: - Calendar and Contacts Targets

    static var calendarAndContactsTargets: [SchemaTargetDescriptor] {
        let calendarVerbs = [
            "calendars", "events", "today", "tomorrow", "week", "next", "past",
            "search", "get", "create", "update", "delete"
        ]
        let contactsVerbs = ["find", "get", "duplicates", "create", "update", "delete"]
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
        let isWrite = ["create", "update", "delete"].contains(verb)
        let meta = SchemaBuilder.object(
            properties: [
                "command": SchemaBuilder.string(),
                "complete": SchemaBuilder.boolean(),
                "partial": SchemaBuilder.boolean(defaultFalse: true),
                "calendarsRead": SchemaBuilder.array(items: SchemaBuilder.object(
                    properties: [
                        "id": SchemaBuilder.string(),
                        "title": SchemaBuilder.string(),
                        "source": SchemaBuilder.string("Calendar Source.")
                    ],
                    required: ["id", "title", "source"]
                )),
                "calendarsSkipped": SchemaBuilder.array(items: SchemaBuilder.object(
                    properties: [
                        "title": SchemaBuilder.string(),
                        "source": SchemaBuilder.string("Calendar Source."),
                        "reason": SchemaBuilder.string()
                    ],
                    required: ["title", "reason"]
                )),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: isWrite ? ["command"] : ["command", "calendarsRead", "calendarsSkipped"],
            additionalProperties: .bool(true)
        )
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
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
                "total": SchemaBuilder.integer(),
                "truncated": SchemaBuilder.boolean(),
                "cardsScanned": SchemaBuilder.integer(),
                "warnings": SchemaBuilder.array(items: SchemaBuilder.string(), defaultEmpty: true),
                "dryRun": SchemaBuilder.boolean(defaultFalse: true)
            ],
            required: ["command"],
            additionalProperties: .bool(true)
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
}
