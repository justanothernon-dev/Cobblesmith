import Foundation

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
    static func directNotAllowed(domainId: String) -> Self {
        Self(
            code: "direct_not_allowed",
            message: "The \(domainId) domain runs only through the Permission Host; --direct is not allowed.",
            exitCode: .permissionOrGuardBlocked
        )
    }
}
