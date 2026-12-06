import Foundation
import SmithCore

extension SchemaCatalog {
    // MARK: - Photos Targets

    static var photosTargets: [SchemaTargetDescriptor] {
        let verbs = [
            "libraries", "query", "get", "albums", "people", "duplicates",
            "export", "import", "edit", "album.create", "album.add", "album.remove"
        ]
        return verbs.map { verb in
            SchemaTargetDescriptor(
                id: "photos.\(verb)",
                kind: "command",
                title: "cobble photos \(verb) Output",
                defaultView: verb == "get" ? .full : .summary,
                build: { photosSchema(verb: verb, view: $0) }
            )
        }
    }

    private static func photosSchema(verb: String, view: OutputView) -> JSONValue {
        var extras: [String: JSONValue] = [
            "libraryPath": SchemaBuilder.string("Emitted only for an explicit non-system --library.")
        ]
        if verb == "duplicates" {
            extras["totalReclaimableBytes"] = SchemaBuilder.integer("Estimated bytes reclaimable across all groups.")
        }
        return SchemaBuilder.listResponse(
            id: "photos.\(verb)",
            title: "cobble photos \(verb) Output",
            description: "Photos list response for cobble photos \(verb) (\(view.rawValue) view).",
            outcomeExtras: extras,
            item: photosItemSchema(verb: verb, view: view)
        )
    }

    private static func photosItemSchema(verb: String, view: OutputView) -> JSONValue {
        switch verb {
        case "libraries":
            return SchemaBuilder.object(
                properties: [
                    "path": SchemaBuilder.string(), "name": SchemaBuilder.string(),
                    "isSystemLibrary": SchemaBuilder.boolean(), "exists": SchemaBuilder.boolean(),
                    "modelVersion": SchemaBuilder.integer(),
                    "sources": SchemaBuilder.array(items: SchemaBuilder.string())
                ],
                required: ["path", "name", "isSystemLibrary", "exists", "sources"],
                additionalProperties: .bool(false)
            )
        case "query":
            return photoAssetSchema(view: view)
        case "albums":
            var properties: [String: JSONValue] = [
                "id": SchemaBuilder.string(), "title": SchemaBuilder.string(),
                "kind": SchemaBuilder.string(enumValues: ["user", "shared"]),
                "path": SchemaBuilder.string(), "assetCount": SchemaBuilder.integer(),
                "startDate": SchemaBuilder.string(), "endDate": SchemaBuilder.string(),
                "owner": SchemaBuilder.string(), "commentCount": SchemaBuilder.integer(),
                "likeCount": SchemaBuilder.integer()
            ]
            if view == .full {
                properties["folderPath"] = SchemaBuilder.string()
                properties["participants"] = SchemaBuilder.array(items: SchemaBuilder.anyObject())
            }
            return SchemaBuilder.object(
                properties: properties,
                required: ["id", "title", "kind", "path", "assetCount"],
                additionalProperties: .bool(false)
            )
        case "duplicates":
            return SchemaBuilder.object(
                properties: [
                    "keeper": photoAssetSchema(view: view),
                    "extras": SchemaBuilder.array(items: photoAssetSchema(view: view)),
                    "matchKind": SchemaBuilder.string(enumValues: ["exact", "sha256", "perceptual"]),
                    "bytesPerCopy": SchemaBuilder.integer(), "reclaimableBytes": SchemaBuilder.integer()
                ],
                required: ["keeper", "extras", "matchKind", "bytesPerCopy", "reclaimableBytes"],
                additionalProperties: .bool(false)
            )
        default:
            return SchemaBuilder.object(
                properties: ["id": SchemaBuilder.string()],
                additionalProperties: .bool(true)
            )
        }
    }

    private static func photoAssetSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(), "filename": SchemaBuilder.string(),
            "originalFilename": SchemaBuilder.string("Omitted when equal to filename."),
            "mediaKind": SchemaBuilder.string(),
            "subtypes": SchemaBuilder.array(items: SchemaBuilder.string()),
            "creationDate": SchemaBuilder.string(), "width": SchemaBuilder.integer(),
            "height": SchemaBuilder.integer(), "duration": SchemaBuilder.number(),
            "title": SchemaBuilder.string(), "caption": SchemaBuilder.string(),
            "isFavorite": SchemaBuilder.boolean(defaultFalse: true),
            "isEdited": SchemaBuilder.boolean(defaultFalse: true),
            "isBurst": SchemaBuilder.boolean(defaultFalse: true),
            "scope": .object([
                "type": .string("string"),
                "enum": .array(["personal", "shared_album", "syndicated"].map(JSONValue.string)),
                "default": .string("personal")
            ]),
            "originalFileSize": SchemaBuilder.integer()
        ]
        if view == .full {
            properties["uti"] = SchemaBuilder.string()
            properties["keywords"] = SchemaBuilder.array(items: SchemaBuilder.string())
            properties["rating"] = SchemaBuilder.integer()
            properties["isHidden"] = SchemaBuilder.boolean(defaultFalse: true)
            properties["burstCount"] = SchemaBuilder.integer()
            properties["location"] = SchemaBuilder.object(
                properties: ["latitude": SchemaBuilder.number(), "longitude": SchemaBuilder.number()],
                required: ["latitude", "longitude"]
            )
        }
        return SchemaBuilder.object(
            properties: properties,
            required: ["id", "filename", "mediaKind"],
            additionalProperties: .bool(false)
        )
    }

    // MARK: - Voice Memos and Transcribe Targets

    static var memosAndTranscribeTargets: [SchemaTargetDescriptor] {
        [
            memosTarget("list", defaultView: Memos.Filters.defaultView, item: memoSummarySchema),
            memosTarget("search", defaultView: Memos.Filters.defaultView, item: memoSummarySchema),
            memosTarget("transcript", defaultView: Memos.Transcript.defaultView, item: memoTranscriptSchema),
            memosTarget("export") { _ in memoExportSchema() },
            SchemaTargetDescriptor(
                id: "transcribe",
                kind: "command",
                title: "cobble transcribe Output",
                defaultView: Transcribe.defaultView,
                build: transcribeSchema
            )
        ]
    }

    private static func memosTarget(
        _ verb: String, defaultView: OutputView = .summary, item: @escaping @Sendable (OutputView) -> JSONValue
    ) -> SchemaTargetDescriptor {
        let id = "memos.\(verb)"
        let title = "cobble memos \(verb) Output"
        return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { view in
            SchemaBuilder.listResponse(
                id: id,
                title: title,
                description: "Voice Memos response for cobble memos \(verb).",
                item: item(view)
            )
        }
    }

    private static func memoSummarySchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(),
            "title": SchemaBuilder.string(),
            "date": SchemaBuilder.string("Recording date in ISO 8601 format."),
            "duration": SchemaBuilder.number(),
            "folder": SchemaBuilder.string(),
            "deleted": SchemaBuilder.boolean(defaultFalse: true),
            "local": SchemaBuilder.boolean("Whether the audio is available on this Mac."),
            "hasEmbeddedTranscript": SchemaBuilder.boolean("Omitted when the availability is unknown.")
        ]
        if view == .full {
            properties["uniqueId"] = SchemaBuilder.string("Recording UUID when available.")
        }
        return SchemaBuilder.object(
            properties: properties, required: ["id", "title", "local"], additionalProperties: .bool(false)
        )
    }

    private static func memoTranscriptSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": SchemaBuilder.string(),
            "title": SchemaBuilder.string(),
            "source": SchemaBuilder.string(enumValues: ["apple_tsrp"]),
            "locale": SchemaBuilder.string(),
            "text": SchemaBuilder.string(),
            "characters": SchemaBuilder.integer()
        ]
        var required = ["id", "source", "text", "characters"]
        if view == .full {
            properties["segments"] = timedTranscriptParts(textKey: "text")
            required.append("segments")
        }
        return SchemaBuilder.object(
            properties: properties, required: required, additionalProperties: .bool(false)
        )
    }

    private static func memoExportSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "id": SchemaBuilder.string(),
                "title": SchemaBuilder.string(),
                "saved": SchemaBuilder.string(),
                "bytes": SchemaBuilder.integer(),
                "mimeType": SchemaBuilder.string()
            ],
            required: ["id", "saved", "bytes"],
            additionalProperties: .bool(false)
        )
    }

    private static func transcribeSchema(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "file": SchemaBuilder.string(),
            "memoId": SchemaBuilder.string(),
            "title": SchemaBuilder.string(),
            "text": SchemaBuilder.string(),
            "duration": SchemaBuilder.number(),
            "characters": SchemaBuilder.integer(),
            "words": timedTranscriptParts(textKey: "word"),
            "saved": SchemaBuilder.array(items: SchemaBuilder.string()),
            "error": errorPayloadSchema(includeBuildInfo: false)
        ]
        if view == .full {
            properties["segments"] = timedTranscriptParts(textKey: "text")
        }
        return SchemaBuilder.listResponse(
            id: "transcribe",
            title: "cobble transcribe Output",
            description: "On-device transcription results, export receipts, and per-file failures.",
            item: SchemaBuilder.object(
                properties: properties, required: ["file"], additionalProperties: .bool(false)
            )
        )
    }

    private static func timedTranscriptParts(textKey: String) -> JSONValue {
        SchemaBuilder.array(items: SchemaBuilder.object(
            properties: [
                textKey: SchemaBuilder.string(),
                "start": SchemaBuilder.number("Start time in seconds."),
                "end": SchemaBuilder.number("End time in seconds."),
                "speaker": SchemaBuilder.string()
            ],
            required: [textKey, "start", "end"],
            additionalProperties: .bool(false)
        ))
    }
}
