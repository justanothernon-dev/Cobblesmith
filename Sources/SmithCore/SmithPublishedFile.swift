import Darwin
import Foundation

/// Caller-supplied error mapping for `SmithPublishedFile` atomic staging, overwrite checks, and rollback.
public struct SmithPublishErrorPolicy: Sendable {
    public var destinationExists: @Sendable (URL) -> SmithError
    public var protectedTarget: @Sendable (String) -> SmithError
    public var publishFailed: @Sendable (String) -> SmithError
    public var rollbackFailed: @Sendable ([String]) -> SmithError

    public init(
        destinationExists: @escaping @Sendable (URL) -> SmithError,
        protectedTarget: @escaping @Sendable (String) -> SmithError,
        publishFailed: @escaping @Sendable (String) -> SmithError,
        rollbackFailed: @escaping @Sendable ([String]) -> SmithError
    ) {
        self.destinationExists = destinationExists
        self.protectedTarget = protectedTarget
        self.publishFailed = publishFailed
        self.rollbackFailed = rollbackFailed
    }

    public static let standard = Self(
        destinationExists: { destination in
            SmithError(
                code: "destination_exists",
                message: "Export destination already exists at \(destination.path).",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Pass --overwrite to replace existing files."
            )
        },
        protectedTarget: { detail in
            SmithError(code: "protected_output_path", message: detail, exitCode: .permissionOrGuardBlocked)
        },
        publishFailed: { detail in
            SmithError(code: "export_failed", message: detail, exitCode: .runtimeOrUncertainFailure)
        },
        rollbackFailed: { unrestored in
            SmithError(
                code: "export_rollback_failed",
                message: "Export failed and could not restore: \(unrestored.joined(separator: "; ")).",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: false
            )
        }
    )
}

/// Pinned single-directory publication context used when committing staged files into an open `O_NOFOLLOW` descriptor.
public struct SmithPublishPinnedContext: Sendable {
    public var directory: URL
    public var outputFD: Int32
    public var scratch: URL
    public var overwrite: Bool
    public var policy: SmithPublishErrorPolicy

    public init(
        directory: URL,
        outputFD: Int32,
        scratch: URL,
        overwrite: Bool,
        policy: SmithPublishErrorPolicy = .standard
    ) {
        self.directory = directory
        self.outputFD = outputFD
        self.scratch = scratch
        self.overwrite = overwrite
        self.policy = policy
    }
}

/// Atomic file publication helper with hardlink/copy backups and reverse-order inode-verified rollback.
public struct SmithPublishedFile: Sendable {
    /// One staged temporary file paired with its final destination URL.
    public struct Stage: Sendable, Equatable {
        public let temp: URL
        public let destination: URL

        public init(temp: URL, destination: URL) {
            self.temp = temp
            self.destination = destination
        }
    }

    /// Publishes staged files into a single pinned `O_NOFOLLOW` directory descriptor, rolling back in reverse order
    /// if any stage fails. Returns non-fatal backup-cleanup warnings, if any.
    @discardableResult
    public static func publishAll(
        _ stages: [Stage],
        context: SmithPublishPinnedContext
    ) throws -> [String] {
        throw SmithError(code: "not_implemented", message: "SmithPublishedFile.publishAll not implemented.")
    }

    /// Publishes staged files across one or more verified output directories (opening parent directories with
    /// `O_NOFOLLOW`), backing up overwritten regular files and rolling back in reverse order on failure.
    @discardableResult
    public static func commit(
        _ stages: [Stage],
        overwrite: Bool,
        scratchDirectory: URL? = nil,
        policy: SmithPublishErrorPolicy = .standard
    ) throws -> [String] {
        throw SmithError(code: "not_implemented", message: "SmithPublishedFile.commit not implemented.")
    }

    /// Stages `data` into a `0600` sibling temporary file inside an `O_NOFOLLOW`-verified parent directory and
    /// atomically renames it to `destination`.
    public static func writeData(
        _ data: Data,
        to destination: URL,
        overwrite: Bool,
        policy: SmithPublishErrorPolicy = .standard
    ) throws {
        throw SmithError(code: "not_implemented", message: "SmithPublishedFile.writeData not implemented.")
    }
}
