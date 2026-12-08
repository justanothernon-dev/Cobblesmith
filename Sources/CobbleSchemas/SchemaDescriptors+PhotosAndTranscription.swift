import Foundation
import SmithCore
import SmithMLContract

extension SchemaCatalog {
    // MARK: - Voice Memos and Transcribe Targets

    static var memosAndTranscribeTargets: [SchemaTargetDescriptor] {
        [
            memosTarget("list", defaultView: SchemaDefaultViews.memosFilters, item: memoSummarySchema),
            memosTarget("search", defaultView: SchemaDefaultViews.memosFilters, item: memoSummarySchema),
            memosTarget("transcript", defaultView: SchemaDefaultViews.memosTranscript, item: memoTranscriptSchema),
            memosTarget("export") { _ in memoExportSchema() },
            memosTarget("stage") { _ in memoStageSchema() },
            SchemaTargetDescriptor(
                id: "transcribe",
                kind: "command",
                title: "cobble transcribe Output",
                defaultView: SchemaDefaultViews.transcribe,
                build: transcribeSchema
            ),
            SchemaTargetDescriptor(id: "photos.score", kind: "command", title: "cobble photos score Output") {
                photosScoreSchema()
            },
            SchemaTargetDescriptor(id: "ml.status", kind: "command", title: "cobble ml status Output") {
                mlStatusSchema()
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
        ] + searchTargets + ["install", "uninstall", "status"].map { verb in
            let id = "ml.listener.\(verb)"
            let title = "cobble ml listener \(verb) Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                mlListenerSchema(id: id, title: title)
            }
        }
    }

    /// The `ml` section of `config.json` that `cobble` itself reads.
    static var mlConfigSchema: JSONValue {
        SchemaBuilder.object(properties: [
            "searchStaleAfterHours": SchemaBuilder.integer(
                "Hours after the last Semantic Index sync before cobble search warns (default 24)."
            ),
            "searchAutoSyncAfterMinutes": SchemaBuilder.integer(
                "Minutes after the last sync before cobble search runs an incremental sync (default 15; 0 disables)."
            ),
            "searchRerankTimeoutSeconds": SchemaBuilder.integer(
                "Seconds cobble search --rerank waits for the classifier before keeping vector order (default 30)."
            ),
            "searchExcludeConversations": SchemaBuilder.array(
                items: SchemaBuilder.string("A Conversation ID, or the Handle of a one-to-one Conversation."),
                description: "Conversations left out of the Semantic Index, such as agent threads. Self-chats are "
                    + "always left out."
            )
        ])
    }

    /// `cobble search` and the flat status `cobble search index status|sync|rebuild` print.
    private static var searchTargets: [SchemaTargetDescriptor] {
        let search = SchemaTargetDescriptor(id: "search", kind: "command", title: "cobble search Output") {
            SchemaBuilder.listResponse(
                id: "search",
                title: "cobble search Output",
                description: "Semantic Index matches, best first, each read live from its Apple app. "
                    + "Top-level warnings report a stale index or a skipped --rerank.",
                item: SchemaBuilder.object(
                    properties: [
                        "domain": SchemaBuilder.string(enumValues: SearchDomainKind.allCases.map(\.rawValue)),
                        "account": SchemaBuilder.string("Account the item belongs to, such as a Mail Account alias."),
                        "id": SchemaBuilder.string("The item's ID in its own domain."),
                        "score": SchemaBuilder.number("Similarity to the query; higher is closer."),
                        "rerankScore": SchemaBuilder.number(
                            "Probability (0 to 1) that the item answers the query. Present only when --rerank "
                                + "succeeded, and results are then ordered by it."
                        ),
                        "spanStart": SchemaBuilder.string("ISO-8601 start of the matched time slice, when sliced."),
                        "spanEnd": SchemaBuilder.string("ISO-8601 end of the matched time slice, when sliced."),
                        "item": SchemaBuilder.anyObject()
                    ],
                    required: ["domain", "id", "score", "item"],
                    additionalProperties: .bool(false)
                )
            )
        }
        return [search] + ["status", "sync", "rebuild"].map { verb in
            let id = "search.index.\(verb)"
            let title = "cobble search index \(verb) Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title) {
                SchemaBuilder.singletonResponse(
                    id: id,
                    title: title,
                    description: "State of the local Semantic Index after the command ran.",
                    properties: [
                        "present": SchemaBuilder.boolean("Whether the index file exists."),
                        "path": SchemaBuilder.string("Where the index file is or would be."),
                        "vectorSpaceId": SchemaBuilder.string("Model revision, dimension and prefix of the vectors."),
                        "syncedAt": SchemaBuilder.string("ISO-8601 time of the last completed sync."),
                        "domainCounts": SchemaBuilder.object(
                            properties: [:],
                            description: "Indexed items per domain.",
                            additionalProperties: SchemaBuilder.integer()
                        ),
                        "totalVectors": SchemaBuilder.integer("Stored vectors."),
                        "stale": SchemaBuilder.boolean("Whether the last sync is older than ml.searchStaleAfterHours."),
                        "warning": SchemaBuilder.string("Why the index is stale and what to run.")
                    ],
                    required: ["present", "path", "domainCounts", "totalVectors", "stale"],
                    additionalProperties: .bool(false)
                )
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

    /// One answer for local text or an image, or one batch item per input line or Media Asset.
    private static func classifySchema() -> JSONValue {
        let kinds = ClassifySchemaKind.allCases.map(\.rawValue)
        return SchemaBuilder.listResponse(
            id: "classify",
            title: "cobble classify Output",
            description: "Decision 3.0 mini answers with each option's probability and the most probable option. "
                + "With --jsonl or --photo-id, results follow input order and each item contains an answer or error. "
                + "--photo-id accepts up to 500 unique Media Asset IDs and classifies previews sized by --max-size "
                + "(default 512, maximum 1024 pixels on the longest edge).",
            item: answerOrError(SchemaBuilder.object(
                properties: [
                    "id": SchemaBuilder.string("The --jsonl line ID or canonical --photo-id Media Asset UUID."),
                    "error": SchemaBuilder.object(
                        properties: ["code": SchemaBuilder.string(), "message": SchemaBuilder.string()],
                        required: ["code", "message"],
                        description: "For --jsonl or --photo-id, why this input has no answer.",
                        additionalProperties: .bool(false)
                    ),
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
                additionalProperties: .bool(false)
            ))
        )
    }

    /// A classify item holds either the whole answer or an error.
    private static func answerOrError(_ item: JSONValue) -> JSONValue {
        guard case .object(var node) = item else { return item }
        let answer = ["kind", "probabilities", "bucket", "modelRevision"]
        node["anyOf"] = .array([
            .object(["required": .array(answer.map(JSONValue.string))]),
            .object(["required": .array([.string("error")])])
        ])
        return .object(node)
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
            "voicemailId": SchemaBuilder.string(),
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
