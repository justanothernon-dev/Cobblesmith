import ArgumentParser
import CobbleNotes
import Foundation
import SmithCore

/// Reads the Note but drives Notes through the helper Shortcut, so it takes the `notes` Write Lane at the
/// read rung and launches Notes itself instead of sending a write-rung warm-up request.
struct NotesExportPDF: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "export-pdf", abstract: "Export a Note as a PDF.")
    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions
    @Argument(help: "Note identifier.") var id: String
    @Option(help: "Output PDF path.") var out: String
    @Flag(help: "Replace an existing file.") var overwrite = false
    var route: CommandRoute {
        let context = NotesWriteContext(operation: "export-pdf", targetId: id)
        return .notesLaneWrite(context, dryRun: false, scopeLevel: "r", warmsUp: false) { _, environment, host in
            let resolved = try notesShortcutsBridge(host, environment, launchesNotes: true)
            return try await renderPage(resolved.bridge.exportPDF(.init(
                id: id, outputPath: WarmHostInvocation.resolvePath(out, host: resolved.host), overwrite: overwrite
            )))
        }
    }
}

extension CommandRoute {
    /// A `cobble notes shortcuts` verb, answered inside the Permission Host as a flat singleton.
    fileprivate static func notesShortcuts(
        scopeLevel: String, serialized: Bool,
        _ body: @escaping (NotesShortcutsBridge, WarmHostInvocation) async throws -> PermissionHostOneShotResult
    ) -> CommandRoute {
        let descriptor = CobbleNotesDomain.descriptor
        var route = CommandRoute.host { _, environment, host in
            let resolved = try notesShortcutsBridge(host, environment)
            return try await body(resolved.bridge, resolved.host)
        }
        route.scopeLevel = scopeLevel
        route.lane = { _ in serialized ? .writeLane(of: descriptor) : .concurrent }
        route.allowsAccountScopedEnumeration = true
        route.delegatesAccountScopeToDomain = true
        return route
    }
}

struct NotesShortcuts: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "shortcuts", abstract: "Manage the opt-in helper Shortcut behind rich Notes commands.",
        subcommands: [Status.self, Install.self, Uninstall.self])

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Report the helper Shortcut and Notes actions.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute {
            .notesShortcuts(scopeLevel: "r", serialized: false) { bridge, _ in
                try SmithRenderer.renderSingleton(await bridge.status())
            }
        }
    }

    struct Install: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Sign and import the helper Shortcut; needs an interactive terminal and no Scope Token.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute {
            .notesShortcuts(scopeLevel: "rw", serialized: false) { bridge, host in
                try SmithRenderer.renderSingleton(await bridge.install(
                    callerInteractiveTTY: host.context.callerInteractiveTTY, scopeRule: host.context.scopeRule
                ))
            }
        }
    }

    struct Uninstall: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Forget the helper Shortcut; needs no Scope Token.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute {
            .notesShortcuts(scopeLevel: "rw", serialized: false) { bridge, host in
                try SmithRenderer.renderSingleton(await bridge.uninstall(scopeRule: host.context.scopeRule))
            }
        }
    }
}
