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

    /// `nil` for commands outside every registered domain (`doctor`, `authorize`, `stop-host`, `scope`, `schema`).
    static func accessRequest(
        _ arguments: [String], command parsed: (any ParsableCommand)? = nil, registry: DomainRegistry = .shared
    ) -> ScopeAccessRequest? {
        guard let command = parsed ?? (try? Cobble.parseAsRoot(arguments)), command is any CobbleCommand,
              let descriptor = descriptor(arguments, registry: registry) else { return nil }
        let declared = (command as? any ScopeLevelDeclaring)?.scopeLevel
        let isLaneWrite = (command as? any WarmHostCommand)?.executionLane.isSerializedWrite == true
        let level = declared ?? (isLaneWrite ? "rw" : "r")
        let mail = command as? any MailReadCommand
        let account = mail.map { $0.selection.account ?? $0.operation.queryAccount } ?? requestedAccount(arguments)
        return ScopeAccessRequest(domainId: descriptor.id, requiredLevel: level,
                                  requestedAccount: account,
                                  allowAccountScopedEnumeration: mail != nil || command is any MailBodyIndexCommand)
    }

    /// Applies the caller's `COBBLE_SCOPE_TOKEN` before any routing, so `--direct` cannot bypass it.
    static func authorizeCaller(_ command: any CobbleCommand, _ arguments: [String]) throws {
        if command.options.direct == true { try requireInProcessAllowed(arguments, insideHost: false) }
        guard let token = ScopeToken.fromEnvironment() else { return }
        if command is Cobble || command is ServePermissionHost || command is SchemaCommand { return }
        guard let request = accessRequest(arguments, command: command) else {
            throw SmithError.scopeDenied("A Scope Token cannot run this command.")
        }
        try ScopePolicyEvaluator.authorize(token: token, document: ScopeStore().load(), request: request)
    }

    static func hostCommand(_ parsed: any ParsableCommand) throws -> any WarmHostCommand {
        let isMail = parsed is any MailReadCommand || parsed is any MailBodyIndexCommand
        if isMail, (parsed as? any CobbleCommand)?.options.direct == true {
            throw SmithError.directNotAllowed(domainId: "mail")
        }
        guard let command = parsed as? any WarmHostCommand,
              command.permissionRequirement != .zeroPermission, command.options.direct != true else {
            throw SmithError(code: "unsupported_command", message: "No handler registered for this host command.",
                             exitCode: .usageError)
        }
        return command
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
