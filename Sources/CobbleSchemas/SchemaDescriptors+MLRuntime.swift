import Foundation
import SmithCore
import SmithMLContract

extension SchemaCatalog {
    /// The flat status `cobble ml status` forwards from `cobble-ml status`.
    static func mlStatusSchema() -> JSONValue {
        SchemaBuilder.singletonResponse(
            id: "ml.status",
            title: "cobble ml status Output",
            description: "Build identity, compiled traits, and cached Core ML model IDs of cobble-ml.",
            properties: [
                "version": SchemaBuilder.string("Cobblesmith version of cobble-ml."),
                "commit": SchemaBuilder.string("Build commit embedded in cobble-ml."),
                "traits": SchemaBuilder.array(items: SchemaBuilder.string("Compiled ML trait.")),
                "cachedModels": SchemaBuilder.array(items: SchemaBuilder.string("Cached Core ML model ID."))
            ],
            required: ["version", "commit", "traits", "cachedModels"],
            additionalProperties: .bool(false)
        )
    }

    /// The flat receipt `cobble ml warm` forwards from `cobble-ml`.
    static func mlWarmSchema() -> JSONValue {
        let families = ModelFamily.allCases.map(\.rawValue)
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
    static func mlPruneSchema() -> JSONValue {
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
}
