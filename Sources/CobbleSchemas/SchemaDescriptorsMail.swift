import SmithCore

extension SchemaCatalog {
    private typealias Field = SchemaBuilder

    static var mailConfigSchema: JSONValue {
        let account = Field.object(
            properties: ["accountId": Field.string(), "addresses": Field.array(items: Field.string())],
            required: ["accountId"])
        return Field.object(properties: ["accounts": Field.object(properties: [:], additionalProperties: account)],
                            required: ["accounts"])
    }

    private static var freshness: JSONValue {
        Field.object(properties: ["storeVersion": Field.string(), "indexModifiedAt": Field.string(),
                                  "walModifiedAt": Field.string(), "latestTimestamp": Field.string(),
                                  "newestDateReceived": Field.string()], required: ["storeVersion"])
    }

    private static var bodyIndexProperties: [String: JSONValue] {
        ["present": Field.boolean(), "storeVersion": Field.string(),
         "watermarkRowId": Field.integer(), "pendingCount": Field.integer()]
    }

    static var mailDiagnosticSchema: JSONValue {
        Field.object(properties: ["fullDiskAccess": Field.string(), "storeVersion": Field.string(),
                                  "storePresent": Field.boolean(), "shmPresent": Field.boolean(),
                                  "walMode": Field.boolean(), "indexFreshness": freshness,
                                  "bodyIndex": Field.object(properties: bodyIndexProperties, required: ["present"])])
    }

    static var mailTargets: [SchemaTargetDescriptor] {
        let metadata = mailMetadataItems.map { name, item in
            mailListTarget(name) { _ in item }
        }
        let emailLists = ["search", "drafts.list"].map { name in
            mailListTarget(name) { mailEmailItem(view: $0, readsBody: false) }
        }
        let bodyReads = ["get", "read", "thread", "drafts.get"].map { name in
            mailListTarget(name, defaultView: .full) { mailEmailItem(view: $0, readsBody: true) }
        }
        let index = ["status", "sync", "rebuild"].map { verb in
            let id = "mail.index.\(verb)"
            let title = "cobble mail index \(verb)"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                Field.singletonResponse(id: id, title: title, description: "Local Mail body index status.",
                                        properties: bodyIndexProperties, required: ["present"],
                                        additionalProperties: .bool(false))
            }
        }
        return (metadata + emailLists + bodyReads + index).sorted { $0.id < $1.id }
    }

    private static func mailListTarget(
        _ name: String, defaultView: OutputView = .summary, item: @escaping @Sendable (OutputView) -> JSONValue
    ) -> SchemaTargetDescriptor {
        let id = "mail." + name
        let title = "cobble " + id.replacingOccurrences(of: ".", with: " ")
        return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { view in
            Field.listResponse(
                id: id, title: title, description: "Account-scoped Apple Mail results.",
                outcomeExtras: ["syncedAt": Field.string("Newest Mail index timestamp when stale."),
                                "newestDateReceived": Field.string("Latest scoped receipt time when stale.")],
                item: item(view)
            )
        }
    }

    private static func mailEmailItem(view: OutputView, readsBody: Bool) -> JSONValue {
        let person = Field.object(properties: ["handle": Field.string(), "name": Field.string()],
                                  required: ["handle"], additionalProperties: .bool(false))
        let trueWhenPresent = JSONValue.object(["type": .string("boolean"), "const": .bool(true)])
        var properties: [String: JSONValue] = [
            "account": Field.string(), "emailId": Field.string(),
            "subject": Field.string(), "summary": Field.string(), "dateReceived": Field.string(),
            "unread": trueWhenPresent, "flagged": trueWhenPresent, "sender": person,
            "recipients": Field.array(items: person, defaultEmpty: true)
        ]
        var required = ["account", "emailId"]
        switch view {
        case .summary:
            properties["summaryTruncated"] = trueWhenPresent
        case .full:
            properties["internetMessageId"] = Field.string()
            if readsBody {
                properties["body"] = Field.string()
                properties["bodyDownloaded"] = Field.boolean()
                properties["bodyState"] = Field.string(
                    enumValues: ["complete", "partialAttachments", "bodyNotDownloaded"]
                )
                required += ["bodyDownloaded", "bodyState"]
            }
        }
        return Field.object(properties: properties, required: required, additionalProperties: .bool(false))
    }

    private static var mailMetadataItems: [String: JSONValue] {
        let attachment = Field.object(properties: [
            "account": Field.string(), "emailId": Field.string(), "name": Field.string(),
            "part": Field.string(), "path": Field.string(), "bytesWritten": Field.integer()
        ], required: ["account", "emailId", "part", "path", "bytesWritten"], additionalProperties: .bool(false))
        let mailbox = Field.object(properties: [
            "account": Field.string(), "path": Field.string(), "kind": Field.string(enumValues: ["physical", "label"]),
            "totalCount": Field.integer(), "unreadCount": Field.integer()
        ], required: ["account", "path", "kind", "totalCount", "unreadCount"], additionalProperties: .bool(false))
        let account = Field.object(
            properties: ["account": Field.string(), "accountId": Field.string(),
                         "addresses": Field.array(items: Field.string())],
            required: ["account", "accountId"], additionalProperties: .bool(false)
        )
        let thread = Field.object(properties: [
            "account": Field.string(), "threadId": Field.string(), "emailCount": Field.integer(),
            "newestDateReceived": Field.string()
        ], required: ["account", "threadId", "emailCount"], additionalProperties: .bool(false))
        return ["accounts": account, "mailboxes": mailbox, "mailboxes.get": mailbox,
                "threads": thread, "attachments.save": attachment]
    }
}
