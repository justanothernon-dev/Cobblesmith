import Darwin
import Foundation
import Security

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

public enum PeerSigningPolicyResolution: Equatable, Sendable {
    case signed(requirement: String)
    case adHocOrUnsigned
}

/// Production verifier backed by `LOCAL_PEERTOKEN`, `SecCodeCopyGuestWithAttributes`, and `SecCodeCheckValidity`.
public struct LivePeerCodeVerifier: PeerCodeVerifier {
    /// Identifiers accepted between ad-hoc debug and test binaries; linker and `codesign -s -` hash suffixes allowed.
    static let debugIdentifiers = [
        "dev.cobblesmith.Cobblesmith", "cobble", "swiftpm-testing-helper", "xctest", "com.apple.xctest"
    ]

    // SecRequirement is an immutable Core Foundation object, safe to share across threads.
    private enum Policy: @unchecked Sendable {
        /// The current process carries a certificate signature: peers must satisfy its designated requirement.
        case designated(SecRequirement)
        /// The current process is a test runner (`xctest` / `swiftpm-testing-helper`).
        case testRunner
        /// The current process is an ad-hoc `cobble` / `Cobblesmith.app` binary: non-test peers must also reside
        /// inside an owned Cobblesmith directory rather than an arbitrary temporary path.
        case adhocLocal(selfDirectory: String?)
    }

    private static let policy = Result { try currentPolicy() }

    public init() {}

    /// Mach services require a certificate-backed designated requirement on both ends.
    public static func xpcPeerSigningPolicy() throws -> PeerSigningPolicyResolution {
        var current: SecCode?
        try check(SecCodeCopySelf([], &current), "self_code_lookup_failed")
        guard let current else { throw PeerVerificationError.untrustedPeer(reason: "self_code_lookup_failed") }
        let validity = SecCodeCheckValidity(current, [], nil)
        if validity == errSecCSUnsigned { return .adHocOrUnsigned }
        try check(validity, "self_signature_invalid")
        let signing = try signingInformation(of: current)
        if signing.isAdhoc { return .adHocOrUnsigned }
        guard !signing.isAdhocOrUnsigned else {
            throw PeerVerificationError.untrustedPeer(reason: "incomplete_signing_information")
        }
        var requirement: SecRequirement?
        try check(SecCodeCopyDesignatedRequirement(signing.staticCode, [], &requirement),
                  "self_designated_requirement_failed")
        var string: CFString?
        guard let requirement else { throw PeerVerificationError.untrustedPeer(reason: "missing_requirement") }
        try check(SecRequirementCopyString(requirement, [], &string), "requirement_string_failed")
        guard let string else { throw PeerVerificationError.untrustedPeer(reason: "missing_requirement_string") }
        return .signed(requirement: string as String)
    }

    public func verifyPeer(socketDescriptor: Int32) throws -> PeerAuditIdentity {
        let token = try PermissionHostSocket.peerAuditToken(descriptor: socketDescriptor)
        let attributes = [kSecGuestAttributeAudit: token] as CFDictionary
        var guest: SecCode?
        try Self.check(SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest), "peer_code_lookup_failed")
        guard let guest else { throw PeerVerificationError.untrustedPeer(reason: "peer_code_lookup_failed") }
        let signing = try Self.signingInformation(of: guest)
        let requirement: SecRequirement
        switch try Self.policy.get() {
        case let .designated(designated):
            guard !signing.isAdhocOrUnsigned else {
                throw PeerVerificationError.untrustedPeer(reason: "adhoc_or_unsigned_peer")
            }
            requirement = designated
        case .testRunner:
            guard let identifier = signing.identifier, Self.isDebugIdentifier(identifier) else {
                throw PeerVerificationError.untrustedPeer(reason: "unrecognized_peer_identifier")
            }
            requirement = try Self.requirement(#"identifier "\#(identifier)""#)
        case let .adhocLocal(selfDirectory):
            guard let identifier = signing.identifier, Self.isDebugIdentifier(identifier) else {
                throw PeerVerificationError.untrustedPeer(reason: "unrecognized_peer_identifier")
            }
            if !Self.isTestRunnerIdentifier(identifier) {
                guard Self.isTrustedAdhocLocation(signing.executablePath, selfDirectory: selfDirectory) else {
                    throw PeerVerificationError.untrustedPeer(reason: "untrusted_adhoc_peer_location")
                }
            }
            requirement = try Self.requirement(#"identifier "\#(identifier)""#)
        }
        try Self.check(SecCodeCheckValidity(guest, [], requirement), "peer_requirement_not_satisfied")
        let pid = token.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }.val.5
        return PeerAuditIdentity(auditTokenData: token, pid: pid_t(bitPattern: pid),
                                 signingIdentifier: signing.identifier)
    }

    static func isDebugIdentifier(_ identifier: String) -> Bool {
        debugIdentifiers.contains { allowed in
            guard identifier != allowed else { return true }
            guard identifier.hasPrefix(allowed + "-") else { return false }
            let suffix = identifier.dropFirst(allowed.count + 1)
            return !suffix.isEmpty && suffix.allSatisfy(\.isHexDigit)
        }
    }

    private static func isTrustedAdhocLocation(_ peerExecutablePath: String?, selfDirectory: String?) -> Bool {
        guard let rawPeer = peerExecutablePath else { return false }
        let resolvedPeer = URL(fileURLWithPath: rawPeer).resolvingSymlinksInPath().path
        let peerDir = (resolvedPeer as NSString).deletingLastPathComponent
        if let selfDirectory, peerDir == selfDirectory { return true }
        let env = ProcessInfo.processInfo.environment
        let home = SmithPaths.homeDirectoryURL(environment: env).resolvingSymlinksInPath().path
        let allowedPrefixes = [
            home + "/Applications/Cobblesmith.app/",
            home + "/.local/opt/cobble/",
            home + "/.local/bin/",
            "/Applications/Cobblesmith.app/"
        ] + (env["COBBLE_APP_BUNDLE"].map { [URL(fileURLWithPath: $0).resolvingSymlinksInPath().path + "/"] } ?? [])
        return allowedPrefixes.contains { resolvedPeer.hasPrefix($0) }
    }

    private static func currentPolicy() throws -> Policy {
        var current: SecCode?
        try check(SecCodeCopySelf([], &current), "self_code_lookup_failed")
        guard let current else { throw PeerVerificationError.untrustedPeer(reason: "self_code_lookup_failed") }
        let signing = try signingInformation(of: current)
        if signing.identifier.map(isTestRunnerIdentifier) == true { return .testRunner }
        if signing.isAdhocOrUnsigned {
            let selfDir = signing.executablePath.map {
                (URL(fileURLWithPath: $0).resolvingSymlinksInPath().path as NSString).deletingLastPathComponent
            }
            return .adhocLocal(selfDirectory: selfDir)
        }
        var designated: SecRequirement?
        try check(SecCodeCopyDesignatedRequirement(signing.staticCode, [], &designated),
                  "self_designated_requirement_failed")
        guard let designated else {
            throw PeerVerificationError.untrustedPeer(reason: "self_designated_requirement_failed")
        }
        return .designated(designated)
    }

    private static func isTestRunnerIdentifier(_ identifier: String) -> Bool {
        identifier.contains("xctest") || identifier.hasPrefix("swiftpm-testing-helper")
    }

    private struct SigningInformation {
        let staticCode: SecStaticCode
        let identifier: String?
        let executablePath: String?
        let isAdhoc: Bool
        let isAdhocOrUnsigned: Bool
    }

    private static func signingInformation(of code: SecCode) throws -> SigningInformation {
        var staticCode: SecStaticCode?
        try check(SecCodeCopyStaticCode(code, [], &staticCode), "static_code_lookup_failed")
        guard let staticCode else { throw PeerVerificationError.untrustedPeer(reason: "static_code_lookup_failed") }
        var raw: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        try check(SecCodeCopySigningInformation(staticCode, flags, &raw), "signing_information_failed")
        let info = raw as? [String: Any] ?? [:]
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let executableURL = info[kSecCodeInfoMainExecutable as String] as? URL
        let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let certificates = info[kSecCodeInfoCertificates as String] as? [Any] ?? []
        let adhoc = codeFlags & SecCodeSignatureFlags.adhoc.rawValue != 0
        return SigningInformation(
            staticCode: staticCode, identifier: identifier, executablePath: executableURL?.path, isAdhoc: adhoc,
            isAdhocOrUnsigned: identifier == nil || adhoc || certificates.isEmpty
        )
    }

    private static func requirement(_ text: String) throws -> SecRequirement {
        var requirement: SecRequirement?
        try check(SecRequirementCreateWithString(text as CFString, [], &requirement), "requirement_compile_failed")
        guard let requirement else { throw PeerVerificationError.untrustedPeer(reason: "requirement_compile_failed") }
        return requirement
    }

    private static func check(_ status: OSStatus, _ reason: String) throws {
        guard status == errSecSuccess else {
            throw PeerVerificationError.untrustedPeer(reason: "\(reason) (\(status))")
        }
    }
}

extension SmithError {
    static func untrustedPermissionHost(_ error: PeerVerificationError) -> Self {
        guard case let .untrustedPeer(reason) = error else { return .permissionHostBusy }
        return Self(
            code: "untrusted_permission_host",
            message: "The Permission Host listener failed code-signing verification: \(reason).",
            exitCode: .permissionOrGuardBlocked,
            remediation: "Reinstall the matching Cobblesmith.app and cobble, then run cobble stop-host --force.",
            retrySafe: false
        )
    }
}
