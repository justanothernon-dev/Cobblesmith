import SmithCore

extension SchemaCatalog {
    static var screenConfigSchema: JSONValue {
        let bundleId: JSONValue = .object(["type": .string("string"), "pattern": .string(#"\S"#)])
        return SchemaBuilder.object(properties: [
            "excludeApps": SchemaBuilder.array(items: bundleId, description: "Excluded bundle IDs.")
        ])
    }

    static var screenTargets: [SchemaTargetDescriptor] {
        [
            screenTarget("windows", description: "Available Capture Targets.", item: screenWindow),
            screenTarget("capture", description: "Published Screen Snapshot.", item: screenReceipt)
        ]
    }

    private static func screenTarget(
        _ verb: String, description: String, item: @escaping @Sendable (OutputView) -> JSONValue
    ) -> SchemaTargetDescriptor {
        let id = "screen." + verb
        let title = "cobble screen " + verb
        return SchemaTargetDescriptor(id: id, kind: "command", title: title) { view in
            SchemaBuilder.listResponse(id: id, title: title, description: description, item: item(view))
        }
    }

    private static func screenWindow(_ view: OutputView) -> JSONValue {
        typealias Field = SchemaBuilder
        let frame = Field.object(properties: [
            "x": Field.number(), "y": Field.number(), "width": Field.number(), "height": Field.number()
        ], required: ["x", "y", "width", "height"], additionalProperties: .bool(false))
        var fields = [
            "windowId": Field.integer(), "appName": Field.string(), "bundleId": Field.string(), "pid": Field.integer(),
            "title": Field.string(), "frame": frame, "onScreen": Field.boolean(), "displayId": Field.integer()
        ]
        if view == .full {
            fields["windowLayer"] = Field.integer()
            fields["active"] = Field.boolean()
        }
        return Field.object(properties: fields,
                            required: ["windowId", "appName", "pid", "frame", "onScreen", "displayId"],
                            additionalProperties: .bool(false))
    }

    private static func screenReceipt(_ view: OutputView) -> JSONValue {
        typealias Field = SchemaBuilder
        var fields = [
            "path": Field.string(), "format": Field.string(enumValues: ["jpeg", "png"]), "widthPx": Field.integer(),
            "heightPx": Field.integer(), "bytes": Field.integer(), "windowId": Field.integer(),
            "appName": Field.string(),
            "bundleId": Field.string(), "document": screenDocument
        ]
        if view == .full { fields["displayId"] = Field.integer() }
        return Field.object(properties: fields,
                            required: ["path", "format", "widthPx", "heightPx", "bytes", "windowId", "appName"],
                            additionalProperties: .bool(false))
    }

    private static var screenDocument: JSONValue {
        typealias Field = SchemaBuilder
        let range = Field.array(items: Field.integer())
        let cell = Field.object(properties: ["rowRange": range, "columnRange": range, "text": Field.string()],
                                required: ["rowRange", "columnRange", "text"], additionalProperties: .bool(false))
        let table = Field.object(properties: [
            "rows": Field.array(items: Field.array(items: cell)), "rowCount": Field.integer(),
            "columnCount": Field.integer()
        ], required: ["rows", "rowCount", "columnCount"], additionalProperties: .bool(false))
        let list = Field.object(properties: ["items": Field.array(items: Field.string())],
                                required: ["items"], additionalProperties: .bool(false))
        let barcode = Field.object(properties: ["symbology": Field.string(), "payload": Field.string()],
                                   required: ["symbology", "payload"], additionalProperties: .bool(false))
        return Field.object(properties: [
            "text": Field.string(), "paragraphs": Field.array(items: Field.string()),
            "tables": Field.array(items: table), "lists": Field.array(items: list),
            "barcodes": Field.array(items: barcode)
        ], required: ["text"], additionalProperties: .bool(false))
    }
}
