import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Messages Targets

    static var messagesTargets: [SchemaTargetDescriptor] {
        let conversationVerbs = ["unread", "recent", "owe", "thread"]
        let writeVerbs = [
            "send", "new", "reply", "react", "unreact", "edit", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway"
        ]
        let reads = conversationVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "messages.\(verb)",
                kind: "command",
                title: "cobble messages \(verb) Output",
                build: { messagesReadSchema(verb: verb) }
            )
        }
        let searchAndWho = [
            SchemaTargetDescriptor(
                id: "messages.search",
                kind: "command",
                title: "cobble messages search Output",
                build: messagesSearchSchema
            ),
            SchemaTargetDescriptor(
                id: "messages.who",
                kind: "command",
                title: "cobble messages who Output",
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

    private static var messageItemSchema: JSONValue {
        SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "at": SchemaBuilder.string(),
                "sender": SchemaBuilder.string(),
                "text": SchemaBuilder.string(),
                "threadRootId": SchemaBuilder.string(),
                "editedAt": SchemaBuilder.string(),
                "isDeleted": SchemaBuilder.boolean(defaultFalse: true),
                "attachments": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
                "reactions": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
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

    private static func messagesReadSchema(verb: String) -> JSONValue {
        let turn = SchemaBuilder.object(
            properties: [
                "sender": SchemaBuilder.string(),
                "at": SchemaBuilder.string(),
                "messages": SchemaBuilder.array(items: messageItemSchema)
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
                "participants": SchemaBuilder.array(items: participantItemSchema, defaultEmpty: true),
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

    private static func messagesSearchSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "conversationId": SchemaBuilder.string(),
                "conversationTitle": SchemaBuilder.string(),
                "participants": SchemaBuilder.array(items: participantItemSchema, defaultEmpty: true),
                "message": messageItemSchema
            ],
            required: ["conversationId", "message"]
        )
        return SchemaBuilder.envelope(
            id: "messages.search",
            title: "cobble messages search Output",
            description: "Matching Message hits returned by cobble messages search.",
            item: item
        )
    }

    private static func messagesWhoSchema() -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "type": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "participants": SchemaBuilder.array(items: participantItemSchema, defaultEmpty: true),
                "lastMessageAt": SchemaBuilder.string(),
                "unread": SchemaBuilder.boolean(defaultFalse: true),
                "error": SchemaBuilder.anyObject()
            ],
            required: ["id", "type"]
        )
        return SchemaBuilder.envelope(
            id: "messages.who",
            title: "cobble messages who Output",
            description: "Conversation summaries matching a Contact Card or Handle.",
            item: item
        )
    }

    private static func messagesWriteSchema(verb: String) -> JSONValue {
        let item = SchemaBuilder.object(
            properties: [
                "conversationId": SchemaBuilder.string(),
                "status": SchemaBuilder.string(),
                "sentMessageId": SchemaBuilder.string(),
                "messageId": SchemaBuilder.string(),
                "markedRead": SchemaBuilder.boolean(),
                "muted": SchemaBuilder.boolean(),
                "unmuted": SchemaBuilder.boolean(),
                "retrySafe": SchemaBuilder.boolean(),
                "created": SchemaBuilder.boolean(),
                "wasRunning": SchemaBuilder.boolean(),
                "warning": SchemaBuilder.string(),
                "hint": SchemaBuilder.string(),
                "nextCommand": SchemaBuilder.string()
            ],
            required: ["status"],
            additionalProperties: .bool(true)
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
                "unread": SchemaBuilder.boolean(),
                "muted": SchemaBuilder.boolean(),
                "pinned": SchemaBuilder.boolean()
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
                defaultView: verb == "get" ? .full : .summary,
                build: { calendarSchema(verb: verb, view: $0) }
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

    private static func calendarSchema(verb: String, view: OutputView) -> JSONValue {
        let calendarRef = SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "source": SchemaBuilder.string("Calendar Source.")
            ],
            required: ["id", "title", "source"]
        )
        let extras: [String: JSONValue] = [
            "window": SchemaBuilder.object(
                properties: ["from": SchemaBuilder.string(), "to": SchemaBuilder.string()],
                required: ["from", "to"],
                description: "Searched window on windowed reads."
            ),
            "calendarsRead": SchemaBuilder.array(
                items: calendarRef,
                description: "Calendars read; present only when a Calendar failed to load or with --view full."
            ),
            "calendarsSkipped": SchemaBuilder.array(
                items: SchemaBuilder.object(
                    properties: [
                        "title": SchemaBuilder.string(),
                        "source": SchemaBuilder.string("Calendar Source."),
                        "reason": SchemaBuilder.string()
                    ],
                    required: ["title", "reason"]
                ),
                description: "Calendars not read, with the reason. Omitted when none."
            )
        ]
        return SchemaBuilder.listResponse(
            id: "calendar.\(verb)",
            title: "cobble calendar \(verb) Output",
            description: "Calendar response for cobble calendar \(verb) (\(view.rawValue) view).",
            outcomeExtras: extras,
            item: calendarItemSchema(verb: verb, view: view)
        )
    }

    private static func calendarItemSchema(verb: String, view: OutputView) -> JSONValue {
        let full = view == .full
        switch verb {
        case "calendars":
            return SchemaBuilder.object(
                properties: [
                    "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
                    "source": SchemaBuilder.string("Calendar Source."), "sourceIdentifier": SchemaBuilder.string(),
                    "writable": SchemaBuilder.boolean(), "type": SchemaBuilder.string(),
                    "colorHex": SchemaBuilder.string(), "isDefault": SchemaBuilder.boolean("True only for the default.")
                ],
                required: ["id", "title", "source", "writable", "type"],
                additionalProperties: .bool(false)
            )
        case "create", "update", "delete":
            return SchemaBuilder.object(
                properties: [
                    "action": SchemaBuilder.string(), "dryRun": SchemaBuilder.boolean(),
                    "deleted": SchemaBuilder.boolean("Present on delete receipts."),
                    "span": SchemaBuilder.string(), "calendar": SchemaBuilder.string(),
                    "calendarId": SchemaBuilder.string(), "source": SchemaBuilder.string(),
                    "start": SchemaBuilder.string(), "end": SchemaBuilder.string(),
                    "startWeekday": SchemaBuilder.string(), "endWeekday": SchemaBuilder.string(),
                    "event": SchemaBuilder.anyObject(),
                    "changes": SchemaBuilder.array(items: SchemaBuilder.anyObject()),
                    "existingAttendees": SchemaBuilder.array(items: SchemaBuilder.anyObject())
                ],
                required: ["action", "dryRun", "calendar", "calendarId", "source", "changes", "existingAttendees"],
                additionalProperties: .bool(false)
            )
        default:
            return calendarEventSchema(isDetail: verb == "get", full: full)
        }
    }

    private static func calendarEventSchema(isDetail: Bool, full: Bool) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
            "start": SchemaBuilder.string(), "end": SchemaBuilder.string(),
            "allDay": SchemaBuilder.boolean("True only for all-day Events."),
            "calendar": SchemaBuilder.string(), "source": SchemaBuilder.string("Calendar Source."),
            "location": SchemaBuilder.string(),
            "isRecurring": SchemaBuilder.boolean("True only for recurring Events.")
        ]
        var required = ["id", "title", "start", "end", "calendar", "source"]
        if isDetail {
            properties["recurrence"] = SchemaBuilder.anyObject()
            properties["organizer"] = SchemaBuilder.anyObject()
            properties["alarms"] = SchemaBuilder.array(items: SchemaBuilder.anyObject())
            properties["attendees"] = SchemaBuilder.array(items: SchemaBuilder.anyObject())
        } else {
            properties["attendeeCount"] = SchemaBuilder.integer("Present only when the Event has attendees.")
        }
        if isDetail || full {
            properties["calendarId"] = SchemaBuilder.string()
            properties["availability"] = SchemaBuilder.string()
            required.append("calendarId")
        }
        if full {
            properties["notes"] = SchemaBuilder.string()
            properties["url"] = SchemaBuilder.string()
        }
        return SchemaBuilder.object(properties: properties, required: required, additionalProperties: .bool(false))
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
