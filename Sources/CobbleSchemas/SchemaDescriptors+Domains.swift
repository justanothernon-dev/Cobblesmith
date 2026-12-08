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
            "path": SchemaBuilder.string("Local file path when the attachment is on disk."),
            "voiceNote": SchemaBuilder.boolean(defaultFalse: true),
            "loading": SchemaBuilder.boolean(defaultFalse: true)
        ]
        if view == .full {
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
        let item = SchemaBuilder.object(
            properties: properties, required: ["id", "type", "participantCount", "turns"],
            additionalProperties: .bool(false)
        )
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
        let item = SchemaBuilder.object(
            properties: properties, required: ["conversationId", "message"], additionalProperties: .bool(false)
        )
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
        let item = SchemaBuilder.object(
            properties: properties, required: ["id", "type", "participantCount"], additionalProperties: .bool(false)
        )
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
                defaultView: verb == "get" ? .full : .summary,
                build: { calendarSchema(verb: verb, view: $0) }
            )
        }
        let contacts = contactsVerbs.map { verb in
            SchemaTargetDescriptor(
                id: "contacts.\(verb)",
                kind: "command",
                title: "cobble contacts \(verb) Output",
                defaultView: verb == "get" ? .full : .summary,
                build: { contactsSchema(verb: verb, view: $0) }
            )
        }
        return calendar + contacts
    }

    private static func calendarSchema(verb: String, view: OutputView) -> JSONValue {
        let calendarRef = SchemaBuilder.object(
            properties: ["id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
                         "source": SchemaBuilder.string("Calendar Source.")],
            required: ["id", "title", "source"], additionalProperties: .bool(false)
        )
        let extras: [String: JSONValue] = [
            "window": SchemaBuilder.object(
                properties: ["from": SchemaBuilder.string(), "to": SchemaBuilder.string()],
                required: ["from", "to"], description: "Searched window on windowed reads."
            ),
            "calendarsRead": SchemaBuilder.array(
                items: calendarRef,
                description: "Calendars read; present only when a Calendar failed to load or with --view full."
            ),
            "calendarsSkipped": SchemaBuilder.array(
                items: SchemaBuilder.object(
                    properties: ["title": SchemaBuilder.string(), "source": SchemaBuilder.string("Calendar Source."),
                                 "reason": SchemaBuilder.string()],
                    required: ["title", "reason"], additionalProperties: .bool(false)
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
                    "action": SchemaBuilder.string(), "dryRun": SchemaBuilder.boolean(defaultFalse: true),
                    "deleted": SchemaBuilder.boolean("Present on delete receipts."),
                    "span": SchemaBuilder.string(), "calendar": SchemaBuilder.string(),
                    "calendarId": SchemaBuilder.string(), "source": SchemaBuilder.string(),
                    "start": SchemaBuilder.string(), "end": SchemaBuilder.string(),
                    "startWeekday": SchemaBuilder.string(), "endWeekday": SchemaBuilder.string(),
                    "event": SchemaBuilder.anyObject(),
                    "changes": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true),
                    "existingAttendees": SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
                ],
                required: ["action", "calendar", "calendarId", "source"],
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
        if !isDetail {
            properties["attendeeCount"] = SchemaBuilder.integer("Present only when the Event has attendees.")
        }
        if full {
            properties["calendarId"] = SchemaBuilder.string()
            properties["availability"] = SchemaBuilder.string()
            properties["notes"] = SchemaBuilder.string()
            properties["url"] = SchemaBuilder.string()
            required.append("calendarId")
            if isDetail {
                properties["recurrence"] = SchemaBuilder.anyObject()
                properties["organizer"] = SchemaBuilder.anyObject()
                properties["alarms"] = SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
                properties["attendees"] = SchemaBuilder.array(items: SchemaBuilder.anyObject(), defaultEmpty: true)
            }
        }
        return SchemaBuilder.object(properties: properties, required: required, additionalProperties: .bool(false))
    }
}
