import CryptoKit
import Foundation

/// Per-domain capability and optional account-alias rule inside `scopes.json`.
public struct ScopeDomainRule: Codable, Sendable, Equatable {
    public let level: String
    public let accounts: [String]?

    public init(level: String, accounts: [String]? = nil) {
        self.level = level
        self.accounts = accounts
    }
}

/// Named agent scope entry stored inside `~/.config/cobble/scopes.json`.
public struct ScopeEntry: Codable, Sendable, Equatable {
    public let tokenSha256: String
    public let createdAt: String
    public let domains: [String: ScopeDomainRule]

    public init(tokenSha256: String, createdAt: String, domains: [String: ScopeDomainRule]) {
        self.tokenSha256 = tokenSha256
        self.createdAt = createdAt
        self.domains = domains
    }

    private enum CodingKeys: String, CodingKey {
        case tokenSha256, createdAt, domains
    }

    /// A file written by a newer Cobblesmith may carry optional capability entries this build does not know.
    /// An entry under `domains` that is not a domain rule (or is `null`) grants nothing and is skipped, so
    /// the rules this build does understand keep working. `domains` itself must still be an object.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tokenSha256 = try container.decode(String.self, forKey: .tokenSha256)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        let entries = try container.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: .domains)
        var rules: [String: ScopeDomainRule] = [:]
        for key in entries.allKeys {
            if let rule = try? entries.decode(ScopeDomainRule.self, forKey: key) {
                rules[key.stringValue] = rule
            }
        }
        domains = rules
    }
}

/// Top-level JSON document stored at `~/.config/cobble/scopes.json` (`0600`).
public struct ScopeFileDocument: Codable, Sendable, Equatable {
    public static let schemaURI = "./schemas/scopes.schema.json"
    public static let supportedVersion = 1

    public let schema: String
    public let version: Int
    public var scopes: [String: ScopeEntry]

    private enum CodingKeys: String, CodingKey {
        case schema = "$schema"
        case version
        case scopes
    }

    public init(
        schema: String = Self.schemaURI,
        version: Int = 1,
        scopes: [String: ScopeEntry] = [:]
    ) {
        self.schema = schema
        self.version = version
        self.scopes = scopes
    }
}

/// Required domain, capability rung, and optional account alias for a command invocation.
public struct ScopeAccessRequest: Sendable, Equatable {
    public let domainId: String
    public let requiredLevel: String
    public let requestedAccount: String?
    /// The handler applies this verified rule to the rows it can enumerate.
    public let allowAccountScopedEnumeration: Bool

    public init(domainId: String, requiredLevel: String, requestedAccount: String? = nil,
                allowAccountScopedEnumeration: Bool = false) {
        self.allowAccountScopedEnumeration = allowAccountScopedEnumeration
        self.domainId = domainId
        self.requiredLevel = requiredLevel
        self.requestedAccount = requestedAccount
    }
}

/// Evaluates descriptor-declared `allowDirect` rules against CLI `--direct` and `config.json`.
public enum DirectExecutionPolicy {
    /// Returns `true` when the command should execute directly in-process, `false` when it must
    /// route through the Permission Host, or throws `direct_not_allowed` when `--direct` is refused.
    public static func shouldRunDirect(
        descriptor: DomainDescriptor?,
        explicitDirect: Bool?,
        configDirect: Bool
    ) throws -> Bool {
        guard let descriptor, !descriptor.allowDirect else { return explicitDirect ?? configDirect }
        if explicitDirect == true { throw SmithError.directNotAllowed(domainId: descriptor.id) }
        // A config-wide `direct: true` never applies to a domain that only runs inside the Permission Host.
        return false
    }
}

public extension SmithError {
    static func scopeDenied(_ message: String) -> Self {
        Self(code: "scope_denied", message: message, exitCode: .permissionOrGuardBlocked)
    }

    static func invalidScopes(_ message: String) -> Self {
        Self(code: "invalid_scopes", message: message, exitCode: .permissionOrGuardBlocked,
             hint: "Keep ~/.config/cobble/scopes.json a regular 0600 file, or recreate it with cobble scope create.")
    }

    static func directNotAllowed(domainId: String) -> Self {
        Self(code: "direct_not_allowed",
             message: "The \(domainId) domain runs only through the Permission Host; --direct is not allowed.",
             exitCode: .permissionOrGuardBlocked)
    }
}

/// The secret an agent presents in `COBBLE_SCOPE_TOKEN`; only its SHA-256 digest is ever stored.
public enum ScopeToken {
    public static let environmentKey = "COBBLE_SCOPE_TOKEN"
    public static let prefix = "cbl_"

    /// The caller's Scope Token, or `nil` for the owner when `COBBLE_SCOPE_TOKEN` is unset.
    /// An explicitly set empty variable is preserved so it fails closed rather than granting owner access.
    public static func fromEnvironment(
        _ environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        environment[environmentKey]
    }

    public static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return prefix + bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Pure Scope Token decision: token digest, domain rung on the descriptor's ladder, then account allowlist.
public enum ScopePolicyEvaluator {
    /// `request` is `nil` for commands a Scope Token may never run (`authorize`, `stop-host`, `scope`, `doctor`).
    @discardableResult
    public static func authorize(
        token: String,
        document: ScopeFileDocument,
        request: ScopeAccessRequest?,
        registry: DomainRegistry = .shared
    ) throws -> ScopeDomainRule {
        let presented = Array(sha256Hex(token).utf8)
        var matched: ScopeEntry?
        // Every entry is compared so timing does not reveal which scope matched.
        for entry in document.scopes.values where constantTimeEqual(presented, Array(entry.tokenSha256.utf8)) {
            matched = entry
        }
        guard let matched else { throw SmithError.scopeDenied("Unknown or revoked Scope Token.") }
        guard let request else { throw SmithError.scopeDenied("A Scope Token cannot run this command.") }
        let wanted = "\(request.domainId):\(request.requiredLevel)"
        guard let rule = matched.domains[request.domainId],
              let descriptor = registry.descriptor(for: request.domainId),
              let granted = descriptor.capabilityLevels.firstIndex(of: rule.level),
              let required = descriptor.capabilityLevels.firstIndex(of: request.requiredLevel),
              granted >= required
        else { throw SmithError.scopeDenied("This Scope Token does not grant \(wanted).") }
        guard let accounts = rule.accounts, !accounts.isEmpty else {
            guard !descriptor.requiresScopedAccounts else {
                throw SmithError.scopeDenied("This Scope Token has no permitted accounts.")
            }
            return rule
        }
        if request.allowAccountScopedEnumeration, request.requestedAccount == nil { return rule }
        guard let account = request.requestedAccount?.lowercased(),
              accounts.contains(where: { $0.lowercased() == account })
        else { throw SmithError.scopeDenied("This Scope Token grants \(wanted) only for its listed accounts.") }
        return rule
    }

    private static func sha256Hex(_ token: String) -> String { ScopeToken.sha256Hex(token) }

    private static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices { difference |= lhs[index] ^ rhs[index] }
        return difference == 0
    }
}

public extension PermissionHostServer {
    typealias ScopeResolver = @Sendable (PermissionHostWireRequest) throws -> ScopeAccessRequest?
}

/// The Permission Host's Layer 2 check. The owner (no token) passes without `scopes.json` existing.
struct PermissionHostScopeGate {
    private var cache: ScopeFileCache
    private let registry: DomainRegistry
    private let resolver: PermissionHostServer.ScopeResolver?

    init(url: URL, registry: DomainRegistry, resolver: PermissionHostServer.ScopeResolver?) {
        cache = ScopeFileCache(store: ScopeStore(url: url))
        self.registry = registry
        self.resolver = resolver
    }

    mutating func authorize(_ request: PermissionHostWireRequest) throws -> ScopeDomainRule? {
        guard let token = request.scopeToken else { return nil }
        let document = try cache.current()
        // A host without a resolver cannot classify the command, so a scoped caller is refused.
        return try ScopePolicyEvaluator.authorize(token: token, document: document, request: try resolver?(request),
                                                 registry: registry)
    }
}
