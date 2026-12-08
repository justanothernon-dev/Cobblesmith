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
            screenTarget("capture", description: "Published Screen Snapshot.", item: screenReceipt),
            screenTarget("record", description: "Published Window Recording.") { _ in screenVideoReceipt },
            screenTarget("buffer.start", description: "Started Replay Buffer.") { _ in
                screenBufferStatus(required: ["sessionId", "windowId", "appName", "maxClipSeconds", "startedAt",
                                              "expiresAt"])
            },
            screenTarget("buffer.status", description: "The caller's Replay Buffer, or why its last one ended.") { _ in
                screenBufferStatus(required: [])
            },
            screenTarget("buffer.export", description: "Published Replay Buffer clip.") { _ in screenVideoReceipt },
            screenTarget("buffer.stop", description: "Replay Buffer stop result.") { _ in
                SchemaBuilder.object(properties: [
                    "stopped": SchemaBuilder.boolean(), "wasRunning": SchemaBuilder.boolean()
                ], required: ["stopped", "wasRunning"], additionalProperties: .bool(false))
            }
        ]
    }

    private static var screenVideoReceipt: JSONValue {
        typealias Field = SchemaBuilder
        return Field.object(properties: [
            "path": Field.string(), "format": Field.string(enumValues: ["mp4", "mov"]),
            "durationSeconds": Field.number("Length of the published video, which can be shorter than requested."),
            "bytes": Field.integer(), "audio": Field.boolean(), "windowId": Field.integer(),
            "appName": Field.string(), "bundleId": Field.string(),
            "sessionId": Field.string("Replay Buffer session; present on buffer export only.")
        ], required: ["path", "format", "durationSeconds", "bytes", "windowId", "appName"],
                            additionalProperties: .bool(false))
    }

    private static func screenBufferStatus(required: [String]) -> JSONValue {
        typealias Field = SchemaBuilder
        return Field.object(properties: [
            "sessionId": Field.string(), "windowId": Field.integer(), "appName": Field.string(),
            "bundleId": Field.string(), "audio": Field.boolean(),
            "maxClipSeconds": Field.integer("Longest clip one export can return."),
            "startedAt": Field.string("ISO 8601 start time."),
            "expiresAt": Field.string("ISO 8601 time the buffer stops by itself."),
            "lastTerminationReason": Field.string(
                "Why the caller's last buffer ended without buffer stop.",
                enumValues: ["expired", "window_closed", "system_stopped"]
            )
        ], required: required, additionalProperties: .bool(false))
    }

    private static func screenTarget(
        _ verb: String, description: String, item: @escaping @Sendable (OutputView) -> JSONValue
    ) -> SchemaTargetDescriptor {
        let id = "screen." + verb
        let title = "cobble screen " + verb.replacingOccurrences(of: ".", with: " ")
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
