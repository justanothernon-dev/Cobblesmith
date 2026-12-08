import CobblePhone
import SmithCore

extension SchemaCatalog {
    private typealias Field = SchemaBuilder

    static var voicemailDiagnosticSchema: JSONValue {
        Field.object(properties: [
            "fullDiskAccess": Field.string(), "storePresent": Field.boolean(), "assetsPresent": Field.boolean(),
            "walMode": Field.boolean(), "shmPresent": Field.boolean(), "walBytes": Field.integer(),
            "storeUpdatedAt": Field.string("ISO-8601 max(mtime(db), mtime(wal))."), "stale": Field.boolean(),
            "schemaSupported": Field.boolean(),
            "newestVoicemailAt": Field.string("ISO-8601 newest live ZDATECREATED.")
        ], required: ["fullDiskAccess", "storePresent", "assetsPresent", "walMode", "shmPresent", "stale"])
    }

    static var voicemailTargets: [SchemaTargetDescriptor] {
        let views: [(String, OutputView)] = [
            ("list", SchemaDefaultViews.voicemailList), ("search", SchemaDefaultViews.voicemailSearch),
            ("get", SchemaDefaultViews.voicemailGet), ("transcript", SchemaDefaultViews.voicemailTranscript)
        ]
        let descriptions = [
            "list": "Voicemail records, newest first.",
            "search": "Voicemails matching sender or Embedded Transcript text within bounded scan budgets.",
            "get": "One Voicemail by UUID.",
            "transcript": "One Voicemail's Apple Embedded Transcript."
        ]
        return views.map { verb, defaultView in
            let id = "voicemail." + verb
            let description = descriptions[verb] ?? ""
            let title = "cobble voicemail \(verb) Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { view in
                var extras = ["syncedAt": Field.string("Local store modification time, only when >24h stale.")]
                if verb == "search" {
                    extras["stoppedEarly"] = trueWhenPresent(
                        "Present when a scan budget stopped the search; resume with nextCursor."
                    )
                }
                let item = verb == "transcript" ? voicemailTranscriptItem(view: view)
                    : voicemailItem(view: view, snippet: verb == "search", inlineTranscript: verb == "get")
                return Field.listResponse(
                    id: id, title: title, description: description, outcomeExtras: extras, item: item
                )
            }
        } + [voicemailAudioTarget(staging: false), voicemailAudioTarget(staging: true)]
    }

    private static func voicemailAudioTarget(staging: Bool) -> SchemaTargetDescriptor {
        let verb = staging ? "stage" : "export"
        let id = "voicemail." + verb
        let title = "cobble voicemail \(verb) Output"
        var properties = ["id": Field.string(), "fileType": Field.string(), "mimeType": Field.string()]
        if staging {
            properties["stagedPath"] = Field.string()
            properties["tempDir"] = Field.string()
        } else {
            properties["saved"] = Field.string()
            properties["bytes"] = Field.integer()
        }
        let item = Field.object(
            properties: properties, required: properties.keys.filter { $0 != "mimeType" }.sorted(),
            additionalProperties: .bool(false)
        )
        return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: .summary) { _ in
            Field.listResponse(
                id: id, title: title, description: staging ? "Staged Voicemail audio." : "Exported Voicemail audio.",
                item: item
            )
        }
    }

    private static func trueWhenPresent(_ description: String? = nil) -> JSONValue {
        var node: [String: JSONValue] = ["type": .string("boolean"), "const": .bool(true)]
        if let description { node["description"] = .string(description) }
        return .object(node)
    }

    private static var voicemailSegments: JSONValue {
        Field.array(items: Field.object(
            properties: ["text": Field.string(), "confidence": Field.number()],
            required: ["text"], additionalProperties: .bool(false)
        ))
    }

    private static let voicemailTextNote = "Untrusted caller speech; fenced under --wrap-untrusted."

    private static func voicemailItem(view: OutputView, snippet: Bool, inlineTranscript: Bool) -> JSONValue {
        var sender: [String: JSONValue] = ["handle": Field.string(), "displayName": Field.string()]
        var properties: [String: JSONValue] = [
            "id": Field.string("Uppercase ZRECORDUUID UUID."), "date": Field.string(),
            "modifiedAt": Field.string(), "duration": Field.number("Seconds."),
            "kind": Field.string(enumValues: VoicemailKind.allCases.map(\.rawValue)),
            "mailbox": Field.string(enumValues: VoicemailMailbox.allCases.map(\.rawValue)),
            "unread": trueWhenPresent(), "hasTranscript": Field.boolean(), "hasAudio": Field.boolean()
        ]
        if snippet { properties["transcriptSnippet"] = Field.string("At most 300 characters. " + voicemailTextNote) }
        if view == .full {
            sender["normalizedHandle"] = Field.string()
            properties["fileType"] = Field.string()
            properties["mimeType"] = Field.string()
            properties["callId"] = Field.string()
            properties["recipient"] = Field.string()
            properties["transcriptionStatus"] = Field.integer()
            properties["transcriptType"] = Field.string()
            if inlineTranscript {
                properties["transcript"] = Field.object(properties: [
                    "source": Field.string(enumValues: [VoicemailSchemaConstants.transcriptSource]),
                    "text": Field.string(voicemailTextNote), "confidence": Field.number(),
                    "segments": voicemailSegments, "segmentsTruncated": trueWhenPresent()
                ], required: ["source", "text"], additionalProperties: .bool(false))
            }
        }
        properties["sender"] = Field.object(
            properties: sender, required: ["handle"], additionalProperties: .bool(false)
        )
        return Field.object(
            properties: properties,
            required: ["id", "date", "duration", "sender", "kind", "mailbox", "hasTranscript", "hasAudio"],
            additionalProperties: .bool(false)
        )
    }

    private static func voicemailTranscriptItem(view: OutputView) -> JSONValue {
        var properties: [String: JSONValue] = [
            "id": Field.string("Uppercase ZRECORDUUID UUID."),
            "source": Field.string(enumValues: [VoicemailSchemaConstants.transcriptSource]),
            "text": Field.string(voicemailTextNote),
            "characters": Field.integer("Character count of the unfenced text."),
            "confidence": Field.number()
        ]
        if view == .full {
            properties["segments"] = voicemailSegments
            properties["segmentsTruncated"] = trueWhenPresent("Present when segments were capped at 2,000.")
        }
        return Field.object(
            properties: properties, required: ["id", "source", "text", "characters"],
            additionalProperties: .bool(false)
        )
    }
}
