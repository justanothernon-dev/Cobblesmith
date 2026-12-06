import ArgumentParser
import Foundation
import SmithCore

struct SchemaTargetSummary: Encodable, Sendable {
    let target: String
    let kind: String
    let title: String
}

struct SchemaCommand: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "schema",
        abstract: "Emit JSON Schema Draft 2020-12 documents for config, scopes, and command outputs."
    )

    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .local(rendered) }

    @Flag(name: .long, help: "List available schema targets.")
    var list = false

    @Option(help: "Schema detail view (summary or full).")
    var view: OutputView?

    @Argument(help: "Schema target, such as config, scopes, doctor, or messages unread.")
    var target: [String] = []

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        if list || target.isEmpty || (target.count == 1 && target[0].lowercased() == "list") {
            let summaries = SchemaCatalog.allTargets.map {
                SchemaTargetSummary(target: $0.id, kind: $0.kind, title: $0.title)
            }
            return try renderPage(SmithPage(results: summaries))
        }

        let normalized = target
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: ".")

        guard let schema = SchemaCatalog.schema(for: normalized, view: view) else {
            throw SmithError(
                code: "not_found",
                message: "Unknown schema target '\(normalized)'.",
                exitCode: .notFound,
                hint: "Run cobble schema --list to see available targets."
            )
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(schema)
        return PermissionHostOneShotResult(
            exitCode: SmithExitCode.success.rawValue,
            stdout: data + Data("\n".utf8),
            stderr: Data()
        )
    }
}
