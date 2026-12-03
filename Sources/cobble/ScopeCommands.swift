import ArgumentParser
import Foundation
import SmithCore

struct ScopeCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scope",
        abstract: "Create, list, and revoke per-agent Scope Tokens.",
        subcommands: [ScopeSetup.self, ScopeCreate.self, ScopeList.self, ScopeRevoke.self]
    )

    @OptionGroup var options: CobbleOptions
}

/// Scope administration runs in-process for the owner; `CommandScope` refuses it to any Scope Token holder.
protocol ScopeAdminCommand: CobbleCommand {}

extension ScopeAdminCommand {
    static var permissionRequirement: CommandPermissionRequirement { .zeroPermission }
}

struct ScopeCreatedResult: Encodable, Sendable {
    let name: String
    let token: String
    let domains: [String: ScopeDomainRule]
    let createdAt: String
    let envHint: String
}

struct ScopeListedResult: Encodable, Sendable {
    let name: String
    let createdAt: String
    let domains: [String: ScopeDomainRule]
}

struct ScopeRevokedResult: Encodable, Sendable {
    let name: String
    let revoked: Bool
}

enum ScopeMinting {
    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError,
                   hint: "Use --allow <domain:level[:account1|account2],...>, such as messages:rw,contacts:r.")
    }

    /// Parses `domain:level[:account1|account2]` grants separated by commas.
    static func parseGrants(_ spec: String, registry: DomainRegistry = .shared) throws -> [String: ScopeDomainRule] {
        var domains: [String: ScopeDomainRule] = [:]
        for grant in spec.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !grant.isEmpty {
            let parts = grant.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2 else { throw usage("Grant \(grant) needs the form domain:level.") }
            guard domains[parts[0]] == nil else { throw usage("Domain \(parts[0]) is granted more than once.") }
            try validate(domain: parts[0], level: parts[1], registry: registry)
            let parsedAccounts = parts.count == 3 ? aliases(parts[2], separator: "|") : nil
            if registry.descriptor(for: parts[0])?.requiresScopedAccounts == true, parsedAccounts == nil {
                throw usage(
                    "Domain \(parts[0]) requires explicit account aliases, such as \(parts[0]):\(parts[1]):work."
                )
            }
            domains[parts[0]] = ScopeDomainRule(level: parts[1], accounts: parsedAccounts)
        }
        return domains
    }

    static func validate(domain: String, level: String, registry: DomainRegistry = .shared) throws {
        guard let descriptor = registry.descriptor(for: domain) else {
            let known = registry.allDescriptors().map(\.id).joined(separator: ", ")
            throw usage("Unknown domain \(domain). Registered domains: \(known).")
        }
        guard descriptor.capabilityLevels.contains(level) else {
            let ladder = descriptor.capabilityLevels.joined(separator: ", ")
            throw usage("Domain \(domain) has no level \(level). Its levels, lowest first: \(ladder).")
        }
    }

    static func aliases(_ text: String, separator: Character) -> [String]? {
        let names = text.split(separator: separator).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return names.isEmpty ? nil : names
    }

    /// Stores only the token's SHA-256 digest and returns the raw token for its single showing.
    static func mint(
        name: String, domains: [String: ScopeDomainRule], replace: Bool, store: ScopeStore = ScopeStore()
    ) throws -> ScopeCreatedResult {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        guard !name.isEmpty, name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw usage("A scope name uses only letters, digits, dots, underscores and hyphens.")
        }
        guard !domains.isEmpty else { throw usage("A scope needs at least one domain grant.") }
        let token = ScopeToken.generate()
        let createdAt = ISO8601DateFormatter().string(from: Date())
        try store.mutate { document in
            guard replace || document.scopes[name] == nil else {
                throw SmithError(code: "scope_exists", message: "Scope \(name) already exists.", exitCode: .usageError,
                                 hint: "Pass --force to replace it; its current token then stops working.")
            }
            document.scopes[name] = ScopeEntry(
                tokenSha256: ScopeToken.sha256Hex(token), createdAt: createdAt, domains: domains
            )
        }
        return ScopeCreatedResult(
            name: name, token: token, domains: domains, createdAt: createdAt,
            envHint: "export \(ScopeToken.environmentKey)=\(token)"
        )
    }
}

struct ScopeCreate: ScopeAdminCommand {
    static let configuration = CommandConfiguration(
        commandName: "create", abstract: "Create a named scope and print its Scope Token once."
    )

    @OptionGroup var options: CobbleOptions
    @Argument(help: "Scope name, such as agent-social.") var name: String
    @Option(help: "Grants as domain:level[:account1|account2], comma-separated.") var allow: String
    @Flag(help: "Replace an existing scope of the same name.") var force = false
    @Flag(help: .hidden) var replace = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        let domains = try ScopeMinting.parseGrants(allow)
        let created = try ScopeMinting.mint(name: name, domains: domains, replace: force || replace)
        return try response([created], commandName: "scope.create")
    }
}

struct ScopeSetup: ScopeAdminCommand {
    static let configuration = CommandConfiguration(
        commandName: "setup", abstract: "Choose each domain's level interactively and print a new Scope Token once."
    )

    @OptionGroup var options: CobbleOptions
    @Option(help: "Scope name; prompted when omitted.") var name: String?
    @Flag(help: "Replace an existing scope of the same name.") var force = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try AuthorizeService(environment: environment).requireInteractiveTTY()
        let scopeName = name ?? prompt("Scope name")
        var domains: [String: ScopeDomainRule] = [:]
        for descriptor in DomainRegistry.shared.allDescriptors() {
            let choices = (["off"] + descriptor.capabilityLevels).joined(separator: "/")
            let level = prompt("\(descriptor.id) [\(choices)] (off)").lowercased()
            guard !level.isEmpty, level != "off" else { continue }
            try ScopeMinting.validate(domain: descriptor.id, level: level)
            let accounts = prompt("\(descriptor.id) account aliases, comma-separated (blank for all)")
            domains[descriptor.id] = ScopeDomainRule(
                level: level, accounts: ScopeMinting.aliases(accounts, separator: ",")
            )
        }
        let created = try ScopeMinting.mint(name: scopeName, domains: domains, replace: force)
        return try response([created], commandName: "scope.setup")
    }

    private func prompt(_ label: String) -> String {
        FileHandle.standardError.write(Data("\(label): ".utf8))
        return (readLine() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct ScopeList: ScopeAdminCommand {
    static let configuration = CommandConfiguration(
        commandName: "list", abstract: "List scope names and grants; tokens are never shown again."
    )

    @OptionGroup var options: CobbleOptions

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        let scopes = try ScopeStore().loadIfPresent().scopes
        let listed = scopes.keys.sorted().compactMap { name in
            scopes[name].map { ScopeListedResult(name: name, createdAt: $0.createdAt, domains: $0.domains) }
        }
        return try response(listed, commandName: "scope.list")
    }
}

struct ScopeRevoke: ScopeAdminCommand {
    static let configuration = CommandConfiguration(
        commandName: "revoke", abstract: "Remove a scope so its Scope Token stops working."
    )

    @OptionGroup var options: CobbleOptions
    @Argument(help: "Scope name to revoke.") var name: String

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try ScopeStore().mutate { document in
            guard document.scopes.removeValue(forKey: name) != nil else {
                throw SmithError(code: "not_found", message: "No scope named \(name).", exitCode: .notFound)
            }
        }
        return try response([ScopeRevokedResult(name: name, revoked: true)], commandName: "scope.revoke")
    }
}
