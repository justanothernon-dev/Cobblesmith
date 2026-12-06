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
                build: { calendarSchema(verb: verb) }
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

    private static func contactsSchema(verb: String, view: OutputView) -> JSONValue {
        let item: JSONValue
        switch verb {
        case "find":
            item = contactsCardSchema(view: view)
        case "get":
            item = contactsCardSchema(view: view, extended: true)
        case "duplicates":
            item = contactsDuplicateGroupSchema()
        case "update":
            let card = contactsCardSchema(view: .full, extended: true)
            item = contactsObject([
                "id": SchemaBuilder.string(), "changedFields": SchemaBuilder.array(items: SchemaBuilder.string()),
                "before": card, "after": card
            ], required: ["id", "changedFields", "before", "after"])
        case "delete":
            item = contactsObject([
                "id": SchemaBuilder.string(), "displayName": SchemaBuilder.string(),
                "deleted": SchemaBuilder.boolean("Whether deletion was verified.")
            ], required: ["id", "displayName", "deleted"])
        default: // create
            item = contactsCardSchema(view: .full, extended: true)
        }
        let extras = verb == "duplicates" ? ["cardsScanned": SchemaBuilder.integer("Contact Cards scanned.")] : [:]
        return SchemaBuilder.listResponse(
            id: "contacts.\(verb)",
            title: "cobble contacts \(verb) Output",
            description: "Contact Cards, duplicate groups, or Write Receipts for cobble contacts \(verb).",
            outcomeExtras: extras,
            item: item
        )
    }

    private static func contactsCardSchema(view: OutputView, extended: Bool = false) -> JSONValue {
        let string = SchemaBuilder.string()
        let labeledValue = contactsObject(
            ["label": string, "value": string],
            required: ["value"]
        )
        let phone = contactsObject(
            [
                "label": string,
                "normalized": SchemaBuilder.string("Normalized phone Handle."),
                "value": SchemaBuilder.string(view == .full
                    ? "Raw phone text when present."
                    : "Raw phone text when it differs from the normalized Handle.")
            ],
            required: ["normalized"]
        )
        var properties: [String: JSONValue] = [
            "id": string,
            "displayName": string,
            "nickname": string,
            "organizationName": string,
            "phones": SchemaBuilder.array(items: phone, defaultEmpty: true),
            "emails": SchemaBuilder.array(items: labeledValue, defaultEmpty: true)
        ]
        if view == .full {
            properties["givenName"] = string
            properties["familyName"] = string
            if extended {
                properties.merge(contactsExtendedCardProperties(labeledValue: labeledValue)) { _, extended in extended }
            }
        }
        return contactsObject(properties, required: ["id", "displayName"])
    }

    private static func contactsExtendedCardProperties(labeledValue: JSONValue) -> [String: JSONValue] {
        let string = SchemaBuilder.string()
        let address = contactsObject(
            [
                "label": string, "street": string, "city": string, "state": string, "postalCode": string,
                "country": string, "isoCountryCode": string, "subLocality": string, "subAdministrativeArea": string
            ]
        )
        let profile = contactsObject(["label": string, "service": string, "username": string, "url": string])
        return [
            "middleName": string,
            "namePrefix": string,
            "nameSuffix": string,
            "previousFamilyName": string,
            "departmentName": string,
            "jobTitle": string,
            "addresses": SchemaBuilder.array(items: address, defaultEmpty: true),
            "urls": SchemaBuilder.array(items: labeledValue, defaultEmpty: true),
            "birthday": string,
            "socialProfiles": SchemaBuilder.array(items: profile, defaultEmpty: true),
            "relations": SchemaBuilder.array(items: labeledValue, defaultEmpty: true),
            "groups": SchemaBuilder.array(items: string, defaultEmpty: true),
            "note": string
        ]
    }

    private static func contactsDuplicateGroupSchema() -> JSONValue {
        let member = contactsObject(
            ["id": SchemaBuilder.string(), "displayName": SchemaBuilder.string()],
            required: ["id", "displayName"]
        )
        return contactsObject(
            [
                "handle": SchemaBuilder.string(),
                "kind": SchemaBuilder.string(enumValues: ["phone", "email"]),
                "contacts": SchemaBuilder.array(items: member)
            ],
            required: ["handle", "kind", "contacts"]
        )
    }

    private static func contactsObject(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        SchemaBuilder.object(properties: properties, required: required, additionalProperties: .bool(false))
    }
}
