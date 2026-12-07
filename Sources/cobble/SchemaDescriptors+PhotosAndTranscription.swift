import Foundation
import SmithCore
import SmithMLContract

extension SchemaCatalog {
    // MARK: - Voice Memos and Transcribe Targets

    static var memosAndTranscribeTargets: [SchemaTargetDescriptor] {
        [
            memosTarget("list", defaultView: Memos.Filters.defaultView, item: memoSummarySchema),
            memosTarget("search", defaultView: Memos.Filters.defaultView, item: memoSummarySchema),
            memosTarget("transcript", defaultView: Memos.Transcript.defaultView, item: memoTranscriptSchema),
            memosTarget("export") { _ in memoExportSchema() },
            memosTarget("stage") { _ in memoStageSchema() },
            SchemaTargetDescriptor(
                id: "transcribe",
                kind: "command",
                title: "cobble transcribe Output",
                defaultView: Transcribe.defaultView,
                build: transcribeSchema
            ),
            SchemaTargetDescriptor(id: "photos.score", kind: "command", title: "cobble photos score Output") {
                photosScoreSchema()
            },
            SchemaTargetDescriptor(id: "ml.warm", kind: "command", title: "cobble ml warm Output") {
                mlWarmSchema()
            },
            SchemaTargetDescriptor(id: "ml.prune", kind: "command", title: "cobble ml prune Output") {
                mlPruneSchema()
            },
            SchemaTargetDescriptor(id: "classify", kind: "command", title: "cobble classify Output") {
                classifySchema()
            },
            SchemaTargetDescriptor(id: "speak", kind: "command", title: "cobble speak Output") {
                speakSchema()
            }
        ] + ["install", "uninstall", "status"].map { verb in
            let id = "ml.listener.\(verb)"
            let title = "cobble ml listener \(verb) Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                mlListenerSchema(id: id, title: title)
            }
        }
    }

    /// The flat status `cobble ml listener install|uninstall|status` print once they are done.
    private static func mlListenerSchema(id: String, title: String) -> JSONValue {
        SchemaBuilder.singletonResponse(
            id: id,
            title: title,
            description: "State of the Model Listener's launchd job after the command ran.",
            properties: [
                "label": SchemaBuilder.string("The launchd job label."),
                "plistPath": SchemaBuilder.string("Where the launchd job file is or would be."),
                "plistInstalled": SchemaBuilder.boolean("Whether the launchd job file exists."),
                "loaded": SchemaBuilder.boolean("Whether launchd holds the job and its listening socket."),
                "running": SchemaBuilder.boolean("Whether a Model Listener process is already running."),
                "pid": SchemaBuilder.integer(),
                "health": SchemaBuilder.anyObject()
            ],
            required: ["label", "plistPath", "plistInstalled", "loaded", "running"],
            additionalProperties: .bool(false)
        )
    }

    /// Read-only Label Scores from `cobble photos score`, one per Media Asset and label.
    private static func photosScoreSchema() -> JSONValue {
        SchemaBuilder.listResponse(
            id: "photos.score",
            title: "cobble photos score Output",
            description: "Read-only SigLIP 2 Label Scores, one per Media Asset and label at or above --threshold.",
            item: SchemaBuilder.object(
                properties: [
                    "mediaAssetId": SchemaBuilder.string("Media Asset UUID."),
                    "label": SchemaBuilder.string("The label as passed to --labels, trimmed."),
                    "score": SchemaBuilder.number("SigLIP 2 probability between 0 and 1."),
                    "degraded": SchemaBuilder.boolean(
                        "Scored from a low-resolution local thumbnail; omitted when false.", defaultFalse: true
                    ),
                    "modelRevision": SchemaBuilder.string("Short pinned revision of the SigLIP 2 model."),
                    "labelSetHash": SchemaBuilder.string("SHA-256 of the sorted, normalized label set.")
                ],
                required: ["mediaAssetId", "label", "score", "modelRevision", "labelSetHash"],
                additionalProperties: .bool(false)
            )
        )
    }

    /// The one-answer page `cobble classify` forwards from `cobble-ml`.
    private static func classifySchema() -> JSONValue {
        let kinds = ClassifySchemaKind.allCases.map(\.rawValue)
        return SchemaBuilder.listResponse(
            id: "classify",
            title: "cobble classify Output",
            description: "Decision 3.0 mini answer: each option's probability and the most probable option.",
            item: SchemaBuilder.object(
                properties: [
                    "kind": SchemaBuilder.string(enumValues: kinds),
                    "winner": SchemaBuilder.string("The most probable option key."),
                    "probability": SchemaBuilder.number("The winner's probability."),
                    "probabilities": SchemaBuilder.object(
                        properties: [:],
                        description: "Probability of each option key; they sum to 1.",
                        additionalProperties: SchemaBuilder.number()
                    ),
                    "bucket": SchemaBuilder.string(
                        "The text bucket that answered.", enumValues: ["E256", "E640", "E1536"]
                    ),
                    "modelRevision": SchemaBuilder.string("Short pinned revision of the model.")
                ],
                required: ["kind", "probabilities", "bucket", "modelRevision"],
                additionalProperties: .bool(false)
            )
        )
    }

    /// The one-receipt page `cobble speak` prints once the audio file is written.
    private static func speakSchema() -> JSONValue {
        SchemaBuilder.listResponse(
            id: "speak",
            title: "cobble speak Output",
            description: "Receipt for the audio file a spoken reply was written to.",
            item: SchemaBuilder.object(
                properties: [
                    "path": SchemaBuilder.string("Absolute path of the written audio file."),
                    "format": SchemaBuilder.string(
                        "Audio container: wav is 16-bit PCM, caf holds Opus.",
                        enumValues: SpeechAudioContainerFormat.allCases.map(\.rawValue)
                    ),
                    "model": SchemaBuilder.string(enumValues: SpeechModelID.allCases.map(\.rawValue)),
                    "voice": SchemaBuilder.string("The voice that spoke the text."),
                    "durationSeconds": SchemaBuilder.number("Length of the audio, in seconds."),
                    "bytes": SchemaBuilder.integer("Size of the written file, in bytes.")
                ],
                required: ["path", "format", "model", "voice", "durationSeconds", "bytes"],
                additionalProperties: .bool(false)
            )
        )
    }

    /// The flat receipt `cobble ml warm` forwards from `cobble-ml`.
    private static func mlWarmSchema() -> JSONValue {
        let families = ["embeddings", "asr", "tts", "siglip2", "d3-mini"]
        return SchemaBuilder.singletonResponse(
            id: "ml.warm",
            title: "cobble ml warm Output",
            description: "Receipt for the model families that are now ready on disk.",
            properties: [
                "warmedFamilies": SchemaBuilder.array(items: SchemaBuilder.string(enumValues: families)),
                "compiledBundles": SchemaBuilder.array(
                    items: SchemaBuilder.string("Core ML model ID whose compiled model was verified.")
                ),
                "cacheRoot": SchemaBuilder.string("Directory holding the Core ML model cache.")
            ],
            required: ["warmedFamilies", "compiledBundles", "cacheRoot"],
            additionalProperties: .bool(false)
        )
    }

    /// The flat receipt `cobble ml prune` forwards from `cobble-ml`.
    private static func mlPruneSchema() -> JSONValue {
        SchemaBuilder.singletonResponse(
            id: "ml.prune",
            title: "cobble ml prune Output",
            description: "Receipt for the cached model revisions that were removed.",
            properties: [
                "removedDirectories": SchemaBuilder.array(
                    items: SchemaBuilder.string("Removed model revision directory.")
                ),
                "freedBytes": SchemaBuilder.integer("Disk space freed, in bytes.")
            ],
            required: ["removedDirectories", "freedBytes"],
            additionalProperties: .bool(false)
        )
    }

    /// The `ml` object on `cobble doctor`: passive status of the optional `cobble-ml` runtime.
    static var mlRuntimeDiagnosticSchema: JSONValue {
        let names = SchemaBuilder.array(items: SchemaBuilder.string())
        let listener = SchemaBuilder.object(
            properties: [
                "plistInstalled": SchemaBuilder.boolean("Whether the Model Listener's launchd job is installed."),
                "running": SchemaBuilder.boolean("Whether a Model Listener process is already running."),
                "pid": SchemaBuilder.integer(),
                "health": SchemaBuilder.anyObject()
            ],
            required: ["plistInstalled", "running"],
            additionalProperties: .bool(false)
        )
        let semanticIndex = SchemaBuilder.object(
            properties: [
                "present": SchemaBuilder.boolean("Whether a Semantic Index exists on this Mac."),
                "syncedAt": SchemaBuilder.string("ISO-8601 time of the last sync."),
                "vectorSpaceId": SchemaBuilder.string()
            ],
            required: ["present"],
            additionalProperties: .bool(false)
        )
        return SchemaBuilder.object(
            properties: [
                "binaryPath": SchemaBuilder.string("Where cobble-ml was found; absent when it is not installed."),
                "commit": SchemaBuilder.string("The build commit cobble-ml reports."),
                "versionMatches": SchemaBuilder.boolean("Whether cobble-ml was built from cobble's commit."),
                "traits": names,
                "licenses": names,
                "cachedModels": names,
                "listener": listener,
                "semanticIndex": semanticIndex
            ],
            required: ["versionMatches", "traits", "licenses", "cachedModels", "listener", "semanticIndex"],
            description: "Passive status of the optional local ML runtime.",
            additionalProperties: .bool(false)
        )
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

    private static func memoStageSchema() -> JSONValue {
        SchemaBuilder.object(
            properties: [
                "stagedPath": SchemaBuilder.string("Owner-only copy of the recording's audio."),
                "tempDir": SchemaBuilder.string("Owner-only directory the caller removes when done."),
                "memo": memoSummarySchema(view: .full)
            ],
            required: ["stagedPath", "tempDir", "memo"],
            additionalProperties: .bool(false)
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
