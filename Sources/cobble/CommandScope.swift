import ArgumentParser
import Foundation
import SmithCore

/// Maps a parsed command onto its domain, capability rung and account for Scope Token and `--direct` checks.
enum CommandScope {
    /// The registered domain owning this invocation, named by its top-level subcommand.
    static func descriptor(_ arguments: [String], registry: DomainRegistry = .shared) -> DomainDescriptor? {
        guard let name = arguments.first(where: { !$0.hasPrefix("-") }) else { return nil }
        let flags = arguments.prefix { $0 != "--" }
        func selects(_ option: String) -> Bool {
            flags.contains { $0 == option || $0.hasPrefix(option + "=") }
        }
        if name == "classify" { return selects("--photo-id") ? registry.descriptor(for: "photos") : nil }
        guard name == "transcribe" else { return registry.descriptor(for: name) }
        return registry.descriptor(for: selects("--voicemail") && !selects("--memo") ? "voicemail" : "memos")
    }

    /// `nil` for commands outside every registered domain (`doctor`, `authorize`, `stop-host`, `scope`, `schema`).
    static func accessRequest(
        _ arguments: [String], command parsed: (any ParsableCommand)? = nil, registry: DomainRegistry = .shared
    ) -> ScopeAccessRequest? {
        guard let command = (parsed ?? (try? Cobble.parseAsRoot(arguments))) as? any CobbleCommand,
              let descriptor = descriptor(arguments, registry: registry) else { return nil }
        let route = command.route
        // A local classification can contain option-looking text or questions. Only Photos reads get its grant.
        if command is Classify, !route.isHostServed { return nil }
        let level = route.scopeLevel ?? (route.lane(.default).isSerializedWrite ? "rw" : "r")
        let account = route.delegatesAccountScopeToDomain ? nil : (route.scopeAccount ?? requestedAccount(arguments))
        return ScopeAccessRequest(domainId: descriptor.id, requiredLevel: level,
                                  requestedAccount: account,
                                  allowAccountScopedEnumeration: route.allowsAccountScopedEnumeration)
    }

    /// Applies the caller's `COBBLE_SCOPE_TOKEN` before any routing, so `--direct` cannot bypass it.
    static func authorizeCaller(_ command: any CobbleCommand, _ arguments: [String]) throws {
        if command.options.direct == true { try requireInProcessAllowed(arguments, insideHost: false) }
        guard let token = ScopeToken.fromEnvironment() else { return }
        if command is Cobble || command is ServePermissionHost || command is SchemaCommand { return }
        // Cross-domain search intersects the token's grants with its own domains and accounts.
        if command.route.enforcesScopeItself { return }
        guard let request = accessRequest(arguments, command: command) else {
            throw SmithError.scopeDenied("A Scope Token cannot run this command.")
        }
        try ScopePolicyEvaluator.authorize(token: token, document: ScopeStore().load(), request: request)
    }

    /// The route of a command the Permission Host may run for a caller.
    static func hostRoute(_ parsed: any ParsableCommand, _ arguments: [String]) throws -> CommandRoute {
        let command = parsed as? any CobbleCommand
        if command?.options.direct == true, let descriptor = descriptor(arguments), !descriptor.allowDirect {
            throw SmithError.directNotAllowed(domainId: descriptor.id)
        }
        guard let command, command.options.direct != true, case let route = command.route, route.isHostServed,
              route.requirement != .requiresPermissionHost(.streaming) else {
            throw SmithError(code: "unsupported_command", message: "No handler registered for this host command.",
                             exitCode: .usageError)
        }
        return route
    }

    static func shouldRunDirect(
        _ command: any CobbleCommand, _ arguments: [String], config: SmithConfig
    ) throws -> Bool {
        try DirectExecutionPolicy.shouldRunDirect(
            descriptor: descriptor(arguments), explicitDirect: command.options.direct, configDirect: config.direct
        )
    }

    /// A domain with `allowDirect == false` never executes in the caller's own process.
    static func requireInProcessAllowed(_ arguments: [String], insideHost: Bool) throws {
        guard !insideHost, let descriptor = descriptor(arguments), !descriptor.allowDirect else { return }
        throw SmithError.directNotAllowed(domainId: descriptor.id)
    }

    private static func requestedAccount(_ arguments: [String]) -> String? {
        let flags = Array(arguments.prefix { $0 != "--" })
        var selected: String?
        for (index, argument) in flags.enumerated() {
            if argument.hasPrefix("--account=") { selected = String(argument.dropFirst("--account=".count)) }
            if argument == "--account", index + 1 < flags.count { selected = flags[index + 1] }
        }
        return selected
    }
}
