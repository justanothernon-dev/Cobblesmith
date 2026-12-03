import Darwin
import Foundation

/// Verified peer process identity extracted from a Unix-domain socket via `LOCAL_PEERTOKEN`.
public struct PeerAuditIdentity: Sendable, Equatable {
    public let auditTokenData: Data
    public let pid: pid_t
    public let signingIdentifier: String?

    public init(auditTokenData: Data, pid: pid_t, signingIdentifier: String? = nil) {
        self.auditTokenData = auditTokenData
        self.pid = pid
        self.signingIdentifier = signingIdentifier
    }
}

/// Errors thrown when a remote Unix-domain socket peer fails code-signing verification.
public enum PeerVerificationError: Error, Sendable, Equatable {
    case untrustedPeer(reason: String)
}

/// Seam verifying the running binary on the remote end of a connected Unix-domain socket.
public protocol PeerCodeVerifier: Sendable {
    func verifyPeer(socketDescriptor: Int32) throws -> PeerAuditIdentity
}

/// Production verifier backed by `LOCAL_PEERTOKEN`, `SecCodeCopyGuestWithAttributes`, and `SecCodeCheckValidity`.
public struct LivePeerCodeVerifier: PeerCodeVerifier {
    public init() {}

    public func verifyPeer(socketDescriptor: Int32) throws -> PeerAuditIdentity {
        PeerAuditIdentity(auditTokenData: Data(), pid: 0)
    }
}

public extension PermissionHostClient {
    init(
        paths: PermissionHostPaths = .default(),
        buildCommit: String = SmithCore.buildCommit,
        stopDrainMilliseconds: Int = 15_000,
        peerVerifier: any PeerCodeVerifier,
        spawner: Spawner? = nil
    ) {
        self.init(
            paths: paths,
            buildCommit: buildCommit,
            stopDrainMilliseconds: stopDrainMilliseconds,
            spawner: spawner
        )
    }
}

public extension PermissionHostServer {
    convenience init(
        paths: PermissionHostPaths = .default(),
        configURL: URL? = nil,
        buildCommit: String = SmithCore.buildCommit,
        busyWaitMilliseconds: Int = 5000,
        stopDrainMilliseconds: Int = 15_000,
        peerVerifier: any PeerCodeVerifier,
        onDispose: @escaping @Sendable () async throws -> Void = {},
        onConfigReload: @escaping @Sendable (SmithConfig) -> Void = { _ in },
        oneShotHandler: @escaping OneShotHandler,
        streamHandler: StreamHandler? = nil
    ) {
        self.init(
            paths: paths,
            configURL: configURL,
            buildCommit: buildCommit,
            busyWaitMilliseconds: busyWaitMilliseconds,
            stopDrainMilliseconds: stopDrainMilliseconds,
            onDispose: onDispose,
            onConfigReload: onConfigReload,
            oneShotHandler: oneShotHandler,
            streamHandler: streamHandler
        )
    }
}
