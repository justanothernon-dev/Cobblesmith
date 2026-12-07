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
}
