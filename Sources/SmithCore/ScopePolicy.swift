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
}

/// Top-level JSON document stored at `~/.config/cobble/scopes.json` (`0600`).
public struct ScopeFileDocument: Codable, Sendable, Equatable {
    public static let schemaURI = "./schemas/scopes.schema.json"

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

    public init(domainId: String, requiredLevel: String, requestedAccount: String? = nil) {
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
        explicitDirect ?? configDirect
    }
}

public extension PermissionHostServer {
    typealias ScopeResolver = @Sendable (PermissionHostWireRequest) throws -> ScopeAccessRequest?

    convenience init(
        paths: PermissionHostPaths = .default(),
        configURL: URL? = nil,
        scopesURL: URL?,
        registry: DomainRegistry = .shared,
        buildCommit: String = SmithCore.buildCommit,
        busyWaitMilliseconds: Int = 5000,
        stopDrainMilliseconds: Int = 15_000,
        scopeResolver: @escaping ScopeResolver,
        oneShotHandler: @escaping OneShotHandler,
        streamHandler: StreamHandler? = nil
    ) {
        self.init(
            paths: paths,
            configURL: configURL,
            buildCommit: buildCommit,
            busyWaitMilliseconds: busyWaitMilliseconds,
            stopDrainMilliseconds: stopDrainMilliseconds,
            oneShotHandler: oneShotHandler,
            streamHandler: streamHandler
        )
    }
}
