import Foundation
import SmithCore

extension SchemaCatalog {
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
            description: "On-device transcription results, export receipts, and per-file failures from either engine.",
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
