import Foundation

private enum LaneCodingKeys: String, CodingKey { case kind, domain }

public struct PermissionHostWireRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case oneShot, streaming, stopHost }
    public enum Lane: Codable, Sendable, Equatable {
        case concurrent
        case serializedWrite(domain: String)

        public static var serializedWrite: Self { .serializedWrite(domain: "default") }

        public init(from decoder: any Decoder) throws {
            if let single = try? decoder.singleValueContainer(), let raw = try? single.decode(String.self) {
                switch raw {
                case "concurrent": self = .concurrent
                // A v1 caller named no domain; its build commit never matches, so the host only ever replies
                // with a mismatch and this lane is never run.
                case "serializedWrite": self = .serializedWrite
                default:
                    throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unknown lane \(raw)")
                }
                return
            }
            let container = try decoder.container(keyedBy: LaneCodingKeys.self)
            let kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "serializedWrite"
            if kind == "concurrent" {
                self = .concurrent
            } else {
                let domain = try container.decodeIfPresent(String.self, forKey: .domain) ?? "default"
                self = .serializedWrite(domain: domain)
            }
        }

        public func encode(to encoder: any Encoder) throws {
            switch self {
            case .concurrent:
                // Encode as v1-compatible string so stopHost and mismatch rotation succeed against an older host.
                var single = encoder.singleValueContainer()
                try single.encode("concurrent")
            case let .serializedWrite(domain):
                var container = encoder.container(keyedBy: LaneCodingKeys.self)
                try container.encode("serializedWrite", forKey: .kind)
                try container.encode(domain, forKey: .domain)
            }
        }

        public var rawValue: String {
            switch self {
            case .concurrent: return "concurrent"
            case .serializedWrite: return "serializedWrite"
            }
        }

        public var isSerializedWrite: Bool {
            if case .serializedWrite = self { return true }
            return false
        }

        public var writeDomain: String? {
            if case let .serializedWrite(domain) = self { return domain }
            return nil
        }
    }

    public let kind: Kind
    public let lane: Lane
    public let buildCommit: String
    public let callerCwd: String
    public let callerInteractiveTTY: Bool
    public let arguments: [String]
    public var scopeToken: String?
    public var drainMilliseconds: Int?
    // Only stop the instance that actually rejected the request during an upgrade race.
    var expectedInstance: UUID?

    public init(kind: Kind, lane: Lane, buildCommit: String, callerCwd: String,
                callerInteractiveTTY: Bool, arguments: [String], scopeToken: String? = nil) {
        self.kind = kind
        self.lane = lane
        self.buildCommit = buildCommit
        self.callerCwd = callerCwd
        self.callerInteractiveTTY = callerInteractiveTTY
        self.arguments = arguments
        self.scopeToken = scopeToken
    }
}

public extension PermissionHostWireRequest.Lane {
    /// The Write Lane a mutating command of this registered domain serializes on.
    static func writeLane(of descriptor: DomainDescriptor) -> Self {
        .serializedWrite(domain: descriptor.writeLane ?? descriptor.id)
    }
}

public struct PermissionHostRequestContext: Sendable {
    public let callerCwd: String
    public let callerInteractiveTTY: Bool
    public let scopeRule: ScopeDomainRule?
    public let config: SmithConfig
    /// SHA-256 of the caller's Scope Token, so a warm service can bind background work to its starter.
    public let scopeTokenDigest: String?

    public init(callerCwd: String, callerInteractiveTTY: Bool, scopeRule: ScopeDomainRule?, config: SmithConfig,
                scopeTokenDigest: String? = nil) {
        self.callerCwd = callerCwd
        self.callerInteractiveTTY = callerInteractiveTTY
        self.scopeRule = scopeRule
        self.config = config
        self.scopeTokenDigest = scopeTokenDigest
    }
}

public typealias PermissionHostWireResponse = PermissionHostOneShotResult

public struct PermissionHostStopResult: Codable, Sendable, Equatable {
    public let stopped: Bool
    public let wasRunning: Bool
    public let hint: String?

    public init(stopped: Bool, wasRunning: Bool, hint: String? = nil) {
        self.stopped = stopped
        self.wasRunning = wasRunning
        self.hint = hint
    }
}

// Each frame is length-prefixed JSON. Command output (including newlines) is opaque to the transport.
enum PermissionHostFrame: Codable, Sendable {
    case result(PermissionHostWireResponse)
    case line(String)
    case stopped(PermissionHostStopResult)
    case mismatch(UUID)
    case failure(SmithExitCode, SmithErrorPayload)

    static func failure(_ error: Error) -> Self {
        let structured = error as? SmithError ?? SmithError(code: "permission_host_error",
                                                               message: error.localizedDescription)
        return .failure(structured.exitCode, structured.payload)
    }

    func checked() throws -> Self {
        if case let .failure(exit, detail) = self {
            throw SmithError(exitCode: exit, payload: detail)
        }
        return self
    }
}

extension SmithError {
    static var permissionHostBusy: Self {
        Self(code: "permission_host_busy", message: "The Permission Host is busy. Retry after active work finishes.",
             exitCode: .permissionOrGuardBlocked, retrySafe: true)
    }

    static func permissionHostMissing(expected: String) -> Self {
        Self(
            code: "permission_host_missing",
            message: "The Cobblesmith.app Permission Host is not installed at \(expected).",
            exitCode: .permissionOrGuardBlocked,
            remediation: "Build and install Cobblesmith.app into ~/Applications or /Applications, set "
                + "COBBLE_APP_BUNDLE to its location, or pass --direct to run with the caller's own grants.",
            retrySafe: true
        )
    }
}
