import Foundation

public struct PermissionHostWireRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case oneShot, streaming, stopHost }
    public enum Lane: String, Codable, Sendable { case concurrent, serializedWrite }

    public let kind: Kind
    public let lane: Lane
    public let buildCommit: String
    public let callerCwd: String
    public let callerInteractiveTTY: Bool
    public let arguments: [String]
    public var drainMilliseconds: Int?
    // Only stop the instance that actually rejected the request during an upgrade race.
    var expectedInstance: UUID?

    public init(kind: Kind, lane: Lane, buildCommit: String, callerCwd: String,
                callerInteractiveTTY: Bool, arguments: [String]) {
        self.kind = kind
        self.lane = lane
        self.buildCommit = buildCommit
        self.callerCwd = callerCwd
        self.callerInteractiveTTY = callerInteractiveTTY
        self.arguments = arguments
    }
}

public struct PermissionHostRequestContext: Sendable {
    public let callerCwd: String
    public let callerInteractiveTTY: Bool
    public let config: GrannyConfig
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
    case failure(GrannyExitCode, GrannyErrorPayload)

    static func failure(_ error: Error) -> Self {
        let structured = error as? GrannyError ?? GrannyError(code: "permission_host_error",
                                                               message: error.localizedDescription)
        return .failure(structured.exitCode, structured.payload)
    }

    func checked() throws -> Self {
        if case let .failure(exit, detail) = self {
            throw GrannyError(exitCode: exit, payload: detail)
        }
        return self
    }
}

extension GrannyError {
    init(exitCode: GrannyExitCode, payload: GrannyErrorPayload) {
        self.exitCode = exitCode
        self.payload = payload
    }

    static var permissionHostBusy: Self {
        Self(code: "permission_host_busy", message: "The Permission Host is busy. Retry after active work finishes.",
             exitCode: .permissionOrGuardBlocked, retrySafe: true)
    }

    static func permissionHostMissing(expected: String) -> Self {
        Self(
            code: "permission_host_missing",
            message: "The Granny.app Permission Host is not installed at \(expected).",
            exitCode: .permissionOrGuardBlocked,
            remediation: "Build and install Granny.app into ~/Applications or /Applications, set "
                + "GRANNY_APP_BUNDLE to its location, or pass --direct to run with the caller's own grants.",
            retrySafe: true
        )
    }
}
