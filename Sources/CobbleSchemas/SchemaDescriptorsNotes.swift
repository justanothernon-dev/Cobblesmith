import SmithCore

extension SchemaCatalog {
    static var notesConfigSchema: JSONValue {
        let account = SchemaBuilder.object(
            properties: [
                "alias": SchemaBuilder.string("Unique case-insensitive Notes Account alias."),
                "accountId": SchemaBuilder.string("Permanent Notes Account identifier.")
            ],
            required: ["alias", "accountId"]
        )
        return SchemaBuilder.object(properties: [
            "accounts": SchemaBuilder.array(items: account),
            "defaultAccount": SchemaBuilder.string("A declared alias or accountId.")
        ])
    }

    static var notesDiagnosticSchema: JSONValue {
        SchemaBuilder.object(
            properties: [
                "fullDiskAccess": SchemaBuilder.string(),
                "storePresent": SchemaBuilder.boolean(),
                "walMode": SchemaBuilder.boolean(),
                "shmPresent": SchemaBuilder.boolean(),
                "walBytes": SchemaBuilder.integer(),
                "shortcutsBridgeInstalled": SchemaBuilder.boolean(),
                "availableActions": SchemaBuilder.array(items: SchemaBuilder.string())
            ],
            required: [
                "fullDiskAccess", "storePresent", "walMode", "shmPresent", "walBytes",
                "shortcutsBridgeInstalled", "availableActions"
            ]
        )
    }

    // MARK: - Read command targets

    private typealias Field = SchemaBuilder

    private static let trueWhenPresent = JSONValue.object(["type": .string("boolean"), "const": .bool(true)])

    static var notesTargets: [SchemaTargetDescriptor] {
        [
            notesListTarget("accounts") { _ in notesAccountItem },
            notesListTarget("folders") { _ in notesFolderItem },
            notesListTarget("list") { notesNoteItem(view: $0, readsBody: false) },
            notesListTarget("get", defaultView: .full) { notesNoteItem(view: $0, readsBody: true) },
            notesListTarget("search", outcomeExtras: [
                "stoppedEarly": trueWhenPresent,
                "scannedCount": Field.integer("Note metadata rows examined."),
                "unreadableCount": Field.integer("Candidate Note bodies that could not be decoded.")
            ]) { notesNoteItem(view: $0, readsBody: false) },
            notesListTarget("tags") { _ in notesTagItem },
            notesListTarget("attachments.inspect", defaultView: .full) { _ in notesAttachmentInspectItem },
            notesListTarget("attachments.export") { _ in notesAttachmentExportItem }
        ] + [
            "create", "update", "move", "trash", "folder.create", "folder.rename", "folder.trash",
            "append", "pin", "unpin", "attach", "checklist", "table.create", "tag.add", "tag.remove", "link.add"
        ].map { action in
            notesListTarget(action) { _ in notesWriteItem(action) }
        } + [notesListTarget("export-pdf") { _ in notesPDFExportItem }] + notesShortcutsTargets
    }

    private static var notesPDFExportItem: JSONValue {
        Field.object(properties: [
            "id": Field.string(), "account": Field.string(), "title": Field.string(), "path": Field.string(),
            "bytesWritten": Field.integer()
        ], required: ["id", "account", "title", "path", "bytesWritten"], additionalProperties: .bool(false))
    }

    /// Flat singletons: the helper Shortcut's state, its install receipt, and its uninstall receipt.
    private static var notesShortcutsTargets: [SchemaTargetDescriptor] {
        let name = Field.string("Name of the helper Shortcut in Shortcuts.")
        let uuid = Field.string("Identifier of the installed helper Shortcut.")
        let actions = Field.array(items: Field.string())
        func target(_ verb: String, _ properties: [String: JSONValue], required: [String]) -> SchemaTargetDescriptor {
            let id = "notes.shortcuts." + verb
            let title = "cobble notes shortcuts " + verb
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                Field.singletonResponse(
                    id: id, title: title, description: "Opt-in Notes helper Shortcut state.",
                    properties: properties, required: required, additionalProperties: .bool(false)
                )
            }
        }
        return [
            target("status", [
                "installed": Field.boolean(), "shortcutName": name, "shortcutUUID": uuid,
                "workflowVersion": Field.integer(), "installedAt": Field.string(),
                "manifestValid": Field.boolean("Whether the recorded Shortcut is still installed."),
                "metadataPresent": Field.boolean("Whether Notes' action metadata could be read."),
                "availableActions": actions, "missingRequirements": actions
            ], required: ["installed", "shortcutName", "manifestValid", "metadataPresent", "availableActions",
                          "missingRequirements"]),
            target("install", [
                "installed": Field.boolean(), "shortcutName": name, "shortcutUUID": uuid,
                "workflowVersion": Field.integer(), "installedAt": Field.string(), "manifestPath": Field.string()
            ], required: [
                "installed", "shortcutName", "shortcutUUID", "workflowVersion", "installedAt", "manifestPath"
            ]),
            target("uninstall", [
                "removedManifest": Field.boolean(), "shortcutName": name, "shortcutUUID": uuid,
                "manualCleanupHint": Field.string()
            ], required: ["removedManifest", "shortcutName", "manualCleanupHint"])
        ]
    }

    private static func notesWriteItem(_ action: String) -> JSONValue {
        Field.object(properties: [
            "id": Field.string(), "coreDataId": Field.string(), "account": Field.string(),
            "folderId": Field.string(), "folderPath": Field.string(), "revision": Field.string(),
            "title": Field.string(), "name": Field.string(), "action": Field.string(enumValues: [action]),
            "engine": Field.string(enumValues: ["scriptingBridge", "shortcuts"]),
            "elapsedMs": Field.integer(),
            "readbackAttempts": Field.integer(), "trashed": trueWhenPresent
        ], required: ["id", "account", "action", "engine"], additionalProperties: .bool(false))
    }

    private static func notesListTarget(
        _ name: String, defaultView: OutputView = .summary, outcomeExtras: [String: JSONValue] = [:],
        item: @escaping @Sendable (OutputView) -> JSONValue
    ) -> SchemaTargetDescriptor {
        let id = "notes." + name
        let title = "cobble " + id.replacingOccurrences(of: ".", with: " ")
        return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { view in
            Field.listResponse(
                id: id, title: title, description: "Account-scoped Apple Notes results.",
                outcomeExtras: outcomeExtras, item: item(view)
            )
        }
    }

    private static var notesAccountItem: JSONValue {
        Field.object(properties: [
            "account": Field.string("Configured alias, or the account identifier."),
            "accountId": Field.string(), "accountName": Field.string(),
            "accountType": Field.string(enumValues: ["icloud", "local", "other"]),
            "noteCount": Field.integer(), "folderCount": Field.integer()
        ], required: ["account", "accountId", "accountName", "accountType", "noteCount", "folderCount"],
                     additionalProperties: .bool(false))
    }

    private static var notesFolderItem: JSONValue {
        Field.object(properties: [
            "id": Field.string(), "account": Field.string(), "name": Field.string(), "path": Field.string(),
            "parentId": Field.string(), "kind": Field.string(enumValues: ["folder", "smart", "system"]),
            "noteCount": Field.integer()
        ], required: ["id", "account", "name", "path", "kind", "noteCount"], additionalProperties: .bool(false))
    }

    private static var notesTagItem: JSONValue {
        Field.object(properties: [
            "tag": Field.string("Lowercased tag without its leading #."), "noteCount": Field.integer(),
            "accounts": Field.array(items: Field.string())
        ], required: ["tag", "noteCount", "accounts"], additionalProperties: .bool(false))
    }

    private static func notesNoteItem(view: OutputView, readsBody: Bool) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": Field.string("Permanent Note identifier."), "account": Field.string(),
            "folderId": Field.string(), "folderPath": Field.string(), "title": Field.string(),
            "snippet": Field.string(), "createdAt": Field.string(), "modifiedAt": Field.string(),
            "revision": Field.string("Opaque token that changes whenever the Note changes."),
            "pinned": trueWhenPresent, "locked": trueWhenPresent, "trashed": trueWhenPresent,
            "shared": trueWhenPresent, "legacyHtmlOnly": trueWhenPresent, "hasChecklist": trueWhenPresent,
            "hasTable": trueWhenPresent, "hasAttachments": trueWhenPresent
        ]
        if view == .full {
            properties["coreDataId"] = Field.string("Local x-coredata:// identifier.")
            if readsBody {
                for (key, value) in notesBodyProperties { properties[key] = value }
            }
        }
        return Field.object(
            properties: properties,
            required: ["id", "account", "folderId", "folderPath", "title", "createdAt", "modifiedAt", "revision"],
            additionalProperties: .bool(false)
        )
    }

    private static var notesBodyProperties: [String: JSONValue] {
        let checklist = Field.object(properties: [
            "id": Field.string(), "text": Field.string(), "checked": Field.boolean(), "indent": Field.integer()
        ], required: ["id", "text", "checked"], additionalProperties: .bool(false))
        let table = Field.object(properties: [
            "attachmentId": Field.string(), "rows": Field.array(items: Field.array(items: Field.string())),
            "rowCount": Field.integer(), "columnCount": Field.integer()
        ], required: ["attachmentId", "rows", "rowCount", "columnCount"], additionalProperties: .bool(false))
        let link = Field.object(properties: [
            "kind": Field.string(enumValues: ["note", "web"]), "url": Field.string(), "text": Field.string(),
            "targetNoteId": Field.string(), "status": Field.string(enumValues: ["found", "missing", "unknown"])
        ], required: ["kind", "url", "status"], additionalProperties: .bool(false))
        let segment = Field.object(properties: [
            "text": Field.string(), "start": Field.number(), "duration": Field.number(), "speaker": Field.string()
        ], required: ["text"], additionalProperties: .bool(false))
        let transcript = Field.object(properties: [
            "attachmentId": Field.string(), "source": Field.string(enumValues: ["apple_notes"]),
            "text": Field.string(), "summary": Field.string(), "truncated": trueWhenPresent,
            "segments": Field.array(items: segment)
        ], required: ["attachmentId", "source", "text", "segments"], additionalProperties: .bool(false))
        let attachment = Field.object(
            properties: notesAttachmentProperties, required: ["id", "typeUti", "localAvailable"],
            additionalProperties: .bool(false)
        )
        return [
            "markdown": Field.string(), "plainText": Field.string(),
            "checklists": Field.array(items: checklist, defaultEmpty: true),
            "tables": Field.array(items: table, defaultEmpty: true),
            "tags": Field.array(items: Field.string(), defaultEmpty: true),
            "links": Field.array(items: link, defaultEmpty: true),
            "attachments": Field.array(items: attachment, defaultEmpty: true),
            "embeddedTranscripts": Field.array(items: transcript, defaultEmpty: true)
        ]
    }

    private static var notesAttachmentProperties: [String: JSONValue] {
        [
            "id": Field.string(), "typeUti": Field.string(), "title": Field.string(), "filename": Field.string(),
            "localAvailable": Field.boolean(), "byteSize": Field.integer(), "ocrSummary": Field.string(),
            "handwritingText": Field.string()
        ]
    }

    private static var notesAttachmentInspectItem: JSONValue {
        var properties = notesAttachmentProperties
        properties["noteId"] = Field.string()
        properties["account"] = Field.string()
        properties["extractedDocument"] = notesRecognizedDocument
        return Field.object(
            properties: properties, required: ["id", "noteId", "account", "typeUti", "localAvailable"],
            additionalProperties: .bool(false)
        )
    }

    private static var notesAttachmentExportItem: JSONValue {
        Field.object(properties: [
            "id": Field.string(), "noteId": Field.string(), "account": Field.string(), "typeUti": Field.string(),
            "path": Field.string(), "bytesWritten": Field.integer(),
            "preview": Field.boolean("Whether Notes exported a preview derivative.")
        ], required: ["id", "noteId", "account", "typeUti", "path", "bytesWritten"],
                     additionalProperties: .bool(false))
    }

    /// `SmithRecognizedDocument`; a cell's row and column ranges encode as `[lower, upper]`.
    private static var notesRecognizedDocument: JSONValue {
        let range = Field.array(items: Field.integer(), description: "Closed range as [lower, upper].")
        let cell = Field.object(properties: [
            "rowRange": range, "columnRange": range, "text": Field.string()
        ], required: ["rowRange", "columnRange", "text"], additionalProperties: .bool(false))
        let table = Field.object(properties: [
            "rows": Field.array(items: Field.array(items: cell)), "rowCount": Field.integer(),
            "columnCount": Field.integer()
        ], required: ["rows", "rowCount", "columnCount"], additionalProperties: .bool(false))
        let list = Field.object(properties: ["items": Field.array(items: Field.string())], required: ["items"],
                                additionalProperties: .bool(false))
        let barcode = Field.object(properties: ["symbology": Field.string(), "payload": Field.string()],
                                   required: ["symbology", "payload"], additionalProperties: .bool(false))
        return Field.object(properties: [
            "text": Field.string(), "paragraphs": Field.array(items: Field.string()),
            "tables": Field.array(items: table), "lists": Field.array(items: list),
            "barcodes": Field.array(items: barcode)
        ], required: ["text", "paragraphs", "tables", "lists", "barcodes"], additionalProperties: .bool(false))
    }
}
