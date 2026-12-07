import CobblePhone
import SmithCore

extension SchemaCatalog {
    static var callsDiagnosticSchema: JSONValue {
        SchemaBuilder.object(properties: [:])
    }

    static var callsTargets: [SchemaTargetDescriptor] {
        [
            SchemaTargetDescriptor(
                id: "calls.list",
                kind: "command",
                title: "cobble calls list Output",
                defaultView: CallsCLI.List.defaultView
            ) { _ in
                SchemaBuilder.listResponse(
                    id: "calls.list",
                    title: "cobble calls list Output",
                    description: "Stub schema for cobble calls list.",
                    item: SchemaBuilder.object(properties: [:], required: ["unimplemented_stub"])
                )
            },
            SchemaTargetDescriptor(
                id: "calls.get",
                kind: "command",
                title: "cobble calls get Output",
                defaultView: CallsCLI.Get.defaultView
            ) { _ in
                SchemaBuilder.listResponse(
                    id: "calls.get",
                    title: "cobble calls get Output",
                    description: "Stub schema for cobble calls get.",
                    item: SchemaBuilder.object(properties: [:], required: ["unimplemented_stub"])
                )
            }
        ]
    }
}
