import Darwin
import Foundation

/// Caller-supplied error mapping for `SmithPublishedFile` atomic staging, overwrite checks, and rollback.
public struct SmithPublishErrorPolicy: Sendable {
    public var destinationExists: @Sendable (URL) -> SmithError
    public var protectedTarget: @Sendable (String) -> SmithError
    public var publishFailed: @Sendable (String) -> SmithError
    public var rollbackFailed: @Sendable ([String]) -> SmithError

    package var discardBackupOnReplacement = false

    package var pathErrors: SmithPathSafetyErrorPolicy {
        .init(invalidPath: protectedTarget, protectedPath: protectedTarget)
    }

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

    @discardableResult
    public static func publishAll(_ stages: [Stage], context: SmithPublishPinnedContext) throws -> [String] {
        let batch = Batch(policy: context.policy)
        let directory = SmithPathSafety.canonicalURL(context.directory)
        batch.directories[directory.path] = context.outputFD
        defer { batch.directories.removeValue(forKey: directory.path) } // The caller owns this descriptor.
        return try batch.run {
            for stage in stages {
                guard SmithPathSafety.canonicalURL(stage.destination.deletingLastPathComponent()).path
                        == directory.path else {
                    throw context.policy.protectedTarget("Export destination is outside the pinned directory.")
                }
                try batch.publish(stage, overwrite: context.overwrite, scratch: context.scratch)
            }
        }
    }

    @discardableResult
    public static func commit(
        _ stages: [Stage], overwrite: Bool, scratchDirectory: URL? = nil, policy: SmithPublishErrorPolicy = .standard
    ) throws -> [String] {
        let batch = Batch(policy: policy)
        return try batch.run {
            for stage in stages { try batch.publish(stage, overwrite: overwrite, scratch: scratchDirectory) }
        }
    }

    public static func writeData(
        _ data: Data, to destination: URL, overwrite: Bool, policy: SmithPublishErrorPolicy = .standard
    ) throws {
        try writeBatch([(destination, data)], overwrite: overwrite, policy: policy)
    }

    /// Allocates a private staging file for producers that need a URL while streaming or rendering.
    package static func makeTemporaryFile(in directory: URL, contents: Data? = nil) throws -> URL {
        let batch = Batch(policy: .standard)
        return try batch.stage(contents, in: directory, createIntermediate: false).url
    }

    /// Keeps staging, publishing and cleanup relative to the same descriptors for the entire transaction.
    package static func writeBatch(
        _ files: [(URL, Data)], overwrite: Bool, createIntermediate: Bool = true,
        policy: SmithPublishErrorPolicy = .standard
    ) throws {
        let batch = Batch(policy: policy)
        var staged: [(temp: Entry, destination: URL)] = []
        defer {
            withExtendedLifetime(batch) {
                for file in staged { _ = file.temp.remove() }
            }
        }
        for (destination, data) in files {
            try batch.validate(destination)
            let temp = try batch.stage(data, in: destination.deletingLastPathComponent(),
                                       createIntermediate: createIntermediate)
            staged.append((temp, destination))
        }
        _ = try batch.run {
            for file in staged {
                try batch.publish(.init(temp: file.temp.url, destination: file.destination), overwrite: overwrite)
            }
        }
    }
}

extension SmithPublishedFile {
    /// Both names remain relative to pinned directories until cleanup or rollback has completed.
    struct Entry {
        let url: URL
        let directory: Int32
        var name: String { url.lastPathComponent }

        func info() -> stat? {
            var info = stat()
            return fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
        }

        func remove() -> Bool { unlinkat(directory, name, 0) == 0 }
    }

    struct Publication {
        let destination: Entry
        let backup: Entry?
        let identity: stat

        func rollback(policy: SmithPublishErrorPolicy) -> String? {
            if let current = destination.info(), Self.matches(current, identity) {
                if let backup {
                    if renameat(backup.directory, backup.name, destination.directory, destination.name) == 0 {
                        return nil
                    }
                } else if destination.remove() {
                    return nil
                }
            } else if policy.discardBackupOnReplacement {
                if backup?.remove() != false { return nil }
            }
            if let backup { return "\(destination.url.path) (previous version kept at \(backup.url.path))" }
            return destination.url.path
        }

        static func matches(_ first: stat, _ second: stat) -> Bool {
            first.st_dev == second.st_dev && first.st_ino == second.st_ino
        }
    }

    static func rollback(_ published: [Publication], policy: SmithPublishErrorPolicy) throws {
        let unrestored = published.reversed().compactMap { $0.rollback(policy: policy) }
        if !unrestored.isEmpty { throw policy.rollbackFailed(unrestored) }
    }

    private final class Batch {
        let policy: SmithPublishErrorPolicy
        var directories: [String: Int32] = [:]
        var published: [Publication] = []

        init(policy: SmithPublishErrorPolicy) { self.policy = policy }
        deinit { for descriptor in directories.values { close(descriptor) } }

        func run(_ operation: () throws -> Void) throws -> [String] {
            do {
                try operation()
            } catch {
                try SmithPublishedFile.rollback(published, policy: policy)
                throw error
            }
            return published.compactMap { file in
                guard let backup = file.backup, !backup.remove() else { return nil }
                return "Export committed. Could not remove backup at \(backup.url.path)."
            }
        }

        func entry(_ url: URL, create: Bool) throws -> Entry {
            let parent = SmithPathSafety.canonicalURL(url.deletingLastPathComponent())
            let name = url.lastPathComponent
            guard url.isFileURL, !name.isEmpty, name != "/", name != ".", name != "..", !url.path.contains("\0") else {
                throw policy.protectedTarget("Export needs a direct file path.")
            }
            let descriptor: Int32
            if let existing = directories[parent.path] {
                descriptor = existing
            } else {
                let policy = self.policy
                descriptor = try SmithPathSafety.openOutputDirectory(
                    parent, createIntermediate: create, policy: policy.pathErrors,
                    ioError: { policy.publishFailed(String(cString: strerror($0))) }
                )
                directories[parent.path] = descriptor
            }
            var pinned = stat()
            var current = stat()
            guard fstat(descriptor, &pinned) == 0, lstat(parent.path, &current) == 0,
                  Publication.matches(current, pinned) else {
                throw policy.protectedTarget("Export directory changed during staging.")
            }
            return Entry(url: url, directory: descriptor)
        }

        func validate(_ url: URL) throws {
            try SmithPathSafety.validateDestinationURL(url, context: .init(policy: policy.pathErrors))
        }

        func stage(_ data: Data?, in directory: URL, createIntermediate: Bool) throws -> Entry {
            let url = directory.appendingPathComponent(".cobble-export-\(UUID()).tmp")
            try validate(url)
            let temp = try entry(url, create: createIntermediate)
            let descriptor = openat(temp.directory, temp.name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw ioError() }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            do {
                if let data {
                    try handle.write(contentsOf: data)
                    try handle.synchronize()
                }
                try handle.close()
                return temp
            } catch {
                _ = temp.remove()
                throw policy.publishFailed(error.localizedDescription)
            }
        }

        func publish(_ stage: Stage, overwrite: Bool, scratch: URL? = nil) throws {
            try Task.checkCancellation()
            try validate(stage.destination)
            try validate(stage.temp)
            let source = try entry(stage.temp, create: false)
            let target = try entry(stage.destination, create: true)
            let staged = try prepareSource(source)
            var backup: Entry?
            if renameatx_np(source.directory, source.name, target.directory, target.name, UInt32(RENAME_EXCL)) != 0 {
                let reason = errno
                guard reason == EEXIST || (overwrite && reason == ENOTSUP) else { throw ioError(reason) }
                guard overwrite else { throw policy.destinationExists(target.url) }
                let folder = scratch ?? target.url.deletingLastPathComponent()
                backup = try backUp(target, in: folder)
                if renameat(source.directory, source.name, target.directory, target.name) != 0 {
                    let failure = ioError()
                    _ = backup?.remove()
                    throw failure
                }
            }
            published.append(Publication(destination: target, backup: backup, identity: staged))
        }

        /// Callers may supply their own staged file. Set its permissions on the opened regular file.
        func prepareSource(_ source: Entry) throws -> stat {
            let descriptor = openat(source.directory, source.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw ioError() }
            defer { close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { throw ioError() }
            guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw policy.publishFailed("The staged export must be a private regular file.")
            }
            if info.st_mode & 0o7777 != 0o600, fchmod(descriptor, 0o600) != 0 { throw ioError() }
            return info
        }

        func backUp(_ target: Entry, in folder: URL) throws -> Entry? {
            guard let previous = target.info() else {
                if errno == ENOENT { return nil }
                throw ioError()
            }
            guard previous.st_mode & S_IFMT == S_IFREG else {
                throw policy.protectedTarget("The export target must be a regular file.")
            }
            let backupURL = folder.appendingPathComponent(".cobble-backup-\(UUID()).tmp")
            try validate(backupURL)
            var backup = try entry(backupURL, create: false)
            if linkat(target.directory, target.name, backup.directory, backup.name, 0) == 0 {
                guard let linked = backup.info(), Publication.matches(linked, previous) else {
                    _ = backup.remove()
                    throw policy.protectedTarget("The export target changed during backup.")
                }
                return backup
            }
            if errno == EXDEV {
                // Rollback must be able to rename the copy back onto the destination volume.
                let sibling = target.url.deletingLastPathComponent().appendingPathComponent(backup.name)
                backup = Entry(url: sibling, directory: target.directory)
            }
            let source = openat(target.directory, target.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { throw ioError() }
            defer { close(source) }
            var opened = stat()
            guard fstat(source, &opened) == 0, Publication.matches(previous, opened) else {
                throw policy.protectedTarget("The export target changed during backup.")
            }
            let copy = openat(backup.directory, backup.name, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard copy >= 0 else { throw ioError() }
            defer { close(copy) }
            guard fcopyfile(source, copy, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                let failure = ioError()
                _ = backup.remove()
                throw failure
            }
            return backup
        }

        func ioError(_ reason: Int32 = errno) -> SmithError {
            policy.publishFailed("Could not publish staged export: \(String(cString: strerror(reason))).")
        }
    }
}
