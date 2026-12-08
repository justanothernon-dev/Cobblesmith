import CobblePhone
import SmithCore

extension SchemaCatalog {
    private typealias Field = SchemaBuilder

    static var callsDiagnosticSchema: JSONValue {
        Field.object(properties: [
            "fullDiskAccess": Field.string(), "storePresent": Field.boolean(), "walMode": Field.boolean(),
            "shmPresent": Field.boolean(), "walBytes": Field.integer(),
            "storeUpdatedAt": Field.string("ISO-8601 max(mtime(db), mtime(wal))."), "stale": Field.boolean(),
            "schemaSupported": Field.boolean(), "newestCallAt": Field.string("ISO-8601 newest ZDATE.")
        ], required: ["fullDiskAccess", "storePresent", "walMode", "shmPresent", "stale"])
    }

    static var callsTargets: [SchemaTargetDescriptor] {
        [
            callsTarget("list", defaultView: SchemaDefaultViews.callsList,
                        description: "Call History records, newest first."),
            callsTarget("get", defaultView: SchemaDefaultViews.callsGet,
                        description: "One Call History record by ID.")
        ]
    }

    private static func callsTarget(
        _ verb: String, defaultView: OutputView, description: String
    ) -> SchemaTargetDescriptor {
        let id = "calls." + verb
        let title = "cobble calls \(verb) Output"
        return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { view in
            Field.listResponse(
                id: id, title: title, description: description,
                outcomeExtras: ["syncedAt": Field.string("Local store modification time, only when >24h stale.")],
                item: callItem(view: view)
            )
        }
    }

    private static func callItem(view: OutputView) -> JSONValue {
        let trueWhenPresent = JSONValue.object(["type": .string("boolean"), "const": .bool(true)])
        var participant: [String: JSONValue] = ["handle": Field.string(), "displayName": Field.string()]
        var properties: [String: JSONValue] = [
            "id": Field.string("ZUNIQUE_ID, or local-only pk-<n>."), "date": Field.string(),
            "duration": Field.number("Seconds."),
            "direction": Field.string(enumValues: CallDirection.allCases.map(\.rawValue)),
            "service": Field.string(enumValues: CallServiceKind.allCases.map(\.rawValue)),
            "media": Field.string(enumValues: CallMediaKind.allCases.map(\.rawValue)),
            "unread": trueWhenPresent, "hasVoicemail": trueWhenPresent
        ]
        if view == .full {
            participant["normalizedHandle"] = Field.string()
            properties["serviceProvider"] = Field.string()
            properties["isoCountryCode"] = Field.string()
            properties["location"] = Field.string("Untrusted caller-ID metadata.")
            properties["originatingDevice"] = Field.string()
            properties["junkConfidence"] = Field.integer()
            properties["blockedByExtension"] = Field.string("Untrusted caller-ID metadata.")
            properties["disconnectedCause"] = Field.integer()
            properties["callTypeRaw"] = Field.integer()
        }
        properties["participants"] = Field.array(
            items: Field.object(properties: participant, required: ["handle"], additionalProperties: .bool(false)),
            defaultEmpty: true
        )
        return Field.object(
            properties: properties,
            required: ["id", "date", "duration", "direction", "service", "media"],
            additionalProperties: .bool(false)
        )
    }
}
