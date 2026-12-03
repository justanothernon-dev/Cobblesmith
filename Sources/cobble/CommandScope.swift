import ArgumentParser
import Foundation
import SmithCore

/// A command on a custom capability ladder names the rung it needs; other commands derive `r` or `rw`.
protocol ScopeLevelDeclaring {
    var scopeLevel: String { get }
}

/// Maps a parsed command onto its domain, capability rung and account for Scope Token and `--direct` checks.
enum CommandScope {
    /// The registered domain owning this invocation, named by its top-level subcommand.
    static func descriptor(_ arguments: [String], registry: DomainRegistry = .shared) -> DomainDescriptor? {
        guard let name = arguments.first(where: { !$0.hasPrefix("-") }) else { return nil }
        // Transcription reads recordings under the Voice Memos domain's grant.
        return registry.descriptor(for: name == "transcribe" ? "memos" : name)
    }

    /// `nil` for commands outside every registered domain (`doctor`, `authorize`, `stop-host`, `scope`).
    static func accessRequest(
        _ arguments: [String], command parsed: (any ParsableCommand)? = nil, registry: DomainRegistry = .shared
    ) -> ScopeAccessRequest? {
        guard let command = parsed ?? (try? Cobble.parseAsRoot(arguments)), command is any CobbleCommand,
              let descriptor = descriptor(arguments, registry: registry) else { return nil }
        let level = (command as? any ScopeLevelDeclaring)?.scopeLevel ?? (isWrite(command) ? "rw" : "r")
        return ScopeAccessRequest(domainId: descriptor.id, requiredLevel: level,
                                  requestedAccount: requestedAccount(arguments))
    }

    /// Applies the caller's `COBBLE_SCOPE_TOKEN` before any routing, so `--direct` cannot bypass it.
    static func enforceCallerToken(_ command: any CobbleCommand, _ arguments: [String]) throws {
        guard let token = ScopeToken.fromEnvironment() else { return }
        if command is Cobble || command is ServePermissionHost { return }
        guard let request = accessRequest(arguments, command: command) else {
            throw SmithError.scopeDenied("A Scope Token cannot run this command.")
        }
        try ScopePolicyEvaluator.authorize(token: token, document: ScopeStore().load(), request: request)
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

    /// Mutating commands hold a Write Lane or carry a `--dry-run` preview flag; a preview only reads.
    private static func isWrite(_ command: any ParsableCommand) -> Bool {
        if let hosted = command as? any HostedMessagesWriteCommand { return hosted.flags.dryRun != true }
        if (command as? any WarmHostCommand)?.executionLane.isSerializedWrite == true { return true }
        let preview = Mirror(reflecting: command).children.first { $0.label == "_dryRun" }?.value as? Flag<Bool>
        return preview?.wrappedValue == false
    }

    private static func requestedAccount(_ arguments: [String]) -> String? {
        let flags = Array(arguments.prefix { $0 != "--" })
        for (index, argument) in flags.enumerated() {
            if argument.hasPrefix("--account=") { return String(argument.dropFirst("--account=".count)) }
            if argument == "--account", index + 1 < flags.count { return flags[index + 1] }
        }
        return nil
    }
}
