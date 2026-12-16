import ArgumentParser
import Foundation
import SmithCore

/// Single-parse routing policy mapping a parsed `CobbleCommand` onto its domain and `--direct` rules.
enum CommandRoutingPolicy {
    /// The route of a command the Permission Host may run for a caller.
    static func hostRoute(_ parsed: any ParsableCommand) throws -> CommandRoute {
        let command = parsed as? any CobbleCommand
        if command?.options.direct == true, let descriptor = command?.route.domain, !descriptor.allowDirect {
            throw SmithError.directNotAllowed(domainId: descriptor.id)
        }
        guard let command, command.options.direct != true, case let route = command.route, route.isHostServed,
              route.requirement != .requiresPermissionHost(.streaming) else {
            throw SmithError(
                code: "unsupported_command",
                message: "No handler registered for this host command.",
                exitCode: .usageError
            )
        }
        return route
    }

    static func shouldRunDirect(_ command: any CobbleCommand, config: SmithConfig) throws -> Bool {
        try DirectExecutionPolicy.shouldRunDirect(
            descriptor: command.route.domain,
            explicitDirect: command.options.direct,
            configDirect: config.direct
        )
    }

    /// A domain with `allowDirect == false` never executes in the caller's own process.
    static func requireInProcessAllowed(descriptor: DomainDescriptor?, insideHost: Bool) throws {
        guard !insideHost, let descriptor, !descriptor.allowDirect else { return }
        throw SmithError.directNotAllowed(domainId: descriptor.id)
    }

    /// Fallback domain lookup used only for non-`CobbleCommand` parses (such as `--help --direct`).
    static func nonCommandDescriptor(
        _ arguments: [String], registry: DomainRegistry = .shared
    ) -> DomainDescriptor? {
        guard let name = arguments.first(where: { !$0.hasPrefix("-") }) else { return nil }
        let flags = arguments.prefix { $0 != "--" }
        func selects(_ option: String) -> Bool {
            flags.contains { $0 == option || $0.hasPrefix(option + "=") }
        }
        if name == "phone" {
            let subcommand = arguments.filter { !$0.hasPrefix("-") }.dropFirst().first
            return registry.descriptor(for: subcommand == "voicemail" ? "voicemail" : "calls")
        }
        if name == "classify" { return selects("--photo-id") ? registry.descriptor(for: "photos") : nil }
        guard name == "transcribe" else { return registry.descriptor(for: name) }
        return registry.descriptor(for: selects("--voicemail") && !selects("--memo") ? "voicemail" : "memos")
    }
}
