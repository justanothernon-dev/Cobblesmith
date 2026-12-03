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

    private static var bodyIndex: JSONValue {
        Field.object(properties: ["present": Field.boolean(), "storeVersion": Field.string(),
                                  "watermarkRowId": Field.integer(), "pendingCount": Field.integer()],
                     required: ["present"])
    }

    static var mailDiagnosticSchema: JSONValue {
        Field.object(properties: ["fullDiskAccess": Field.string(), "storeVersion": Field.string(),
                                  "storePresent": Field.boolean(), "shmPresent": Field.boolean(),
                                  "walMode": Field.boolean(), "indexFreshness": freshness, "bodyIndex": bodyIndex])
    }

    static var mailTargets: [SchemaTargetDescriptor] {
        let person = Field.object(properties: ["handle": Field.string(), "displayName": Field.string()],
                                  required: ["handle"])
        let emailProperties: [String: JSONValue] = [
            "account": Field.string(), "emailId": Field.string(), "internetMessageId": Field.string(),
            "subject": Field.string(), "summary": Field.string(), "dateReceived": Field.string(),
            "read": Field.boolean(), "flagged": Field.boolean(), "sender": person,
            "recipients": Field.array(items: person)
        ]
        let emailRequired = ["account", "emailId", "read", "flagged"]
        let email = Field.object(properties: emailProperties, required: emailRequired)
        var bodyProperties = emailProperties
        bodyProperties["body"] = Field.string()
        bodyProperties["bodyDownloaded"] = Field.boolean()
        bodyProperties["bodyState"] = Field.string(enumValues: ["complete", "partialAttachments", "bodyNotDownloaded"])
        let body = Field.object(properties: bodyProperties, required: emailRequired + ["bodyDownloaded", "bodyState"])
        let attachment = Field.object(properties: [
            "account": Field.string(), "emailId": Field.string(), "name": Field.string(),
            "part": Field.string(), "path": Field.string(), "bytesWritten": Field.integer()
        ], required: ["account", "emailId", "part", "path", "bytesWritten"])
        let mailbox = Field.object(properties: [
            "account": Field.string(), "path": Field.string(), "kind": Field.string(enumValues: ["physical", "label"]),
            "totalCount": Field.integer(), "unreadCount": Field.integer()
        ], required: ["account", "path", "kind", "totalCount", "unreadCount"])
        let account = Field.object(
            properties: ["account": Field.string(), "accountId": Field.string(),
                         "addresses": Field.array(items: Field.string())],
            required: ["account", "accountId"]
        )
        let thread = Field.object(properties: [
            "account": Field.string(), "threadId": Field.string(), "emailCount": Field.integer(),
            "newestDateReceived": Field.string()
        ], required: ["account", "threadId", "emailCount"])
        let items = ["accounts": account, "mailboxes": mailbox, "mailboxes.get": mailbox,
                     "threads": thread, "drafts.list": email, "search": email, "get": body,
                     "read": body, "thread": body, "drafts.get": body, "attachments.save": attachment,
                     "index.status": bodyIndex, "index.sync": bodyIndex, "index.rebuild": bodyIndex]
        let meta = Field.object(properties: ["command": Field.string(), "version": Field.string(),
                                             "commit": Field.string(), "indexFreshness": freshness],
                                required: ["command", "indexFreshness"])
        // `mail index status` never opens Mail's own store, so it reports no freshness.
        let statusMeta = Field.object(properties: ["command": Field.string(), "version": Field.string(),
                                                   "commit": Field.string()], required: ["command"])
        return items.sorted { $0.key < $1.key }.map { name, item in
            let id = "mail." + name
            let title = "cobble " + id.replacingOccurrences(of: ".", with: " ")
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                Field.envelope(id: id, title: title, description: "Account-scoped Apple Mail results.",
                               meta: name == "index.status" ? statusMeta : meta, item: item)
            }
        }
    }
}
