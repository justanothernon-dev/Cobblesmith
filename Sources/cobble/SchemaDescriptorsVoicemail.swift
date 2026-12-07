import CobblePhone
import SmithCore

extension SchemaCatalog {
    static var voicemailDiagnosticSchema: JSONValue {
        SchemaBuilder.object(properties: [:])
    }

    static var voicemailTargets: [SchemaTargetDescriptor] {
        let specs: [(String, OutputView)] = [
            ("voicemail.list", VoicemailCLI.List.defaultView),
            ("voicemail.search", VoicemailCLI.Search.defaultView),
            ("voicemail.get", VoicemailCLI.Get.defaultView),
            ("voicemail.transcript", VoicemailCLI.Transcript.defaultView)
        ]
        return specs.map { id, defaultView in
            let title = "cobble " + id.replacingOccurrences(of: ".", with: " ") + " Output"
            return SchemaTargetDescriptor(id: id, kind: "command", title: title, defaultView: defaultView) { _ in
                SchemaBuilder.listResponse(
                    id: id,
                    title: title,
                    description: "Stub schema for \(title).",
                    item: SchemaBuilder.object(properties: [:], required: ["unimplemented_stub"])
                )
            }
        }
    }
}
