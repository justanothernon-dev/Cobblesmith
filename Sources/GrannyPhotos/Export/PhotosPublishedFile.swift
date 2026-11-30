import Darwin
import Foundation
import GrannyCore

/// Keeps the previous file until every staged file has been published in the pinned output directory.
struct PhotosPublishedFile {
    let directory: Int32
    let name: String
    let backup: URL?
    private let device: dev_t
    private let inode: ino_t

    struct Stage {
        let temp: URL
        let destination: URL
    }

    static func publishAll(
        _ commits: [Stage], to directory: URL, in output: Int32, scratch: URL, overwrite: Bool
    ) throws -> [String] {
        var published: [PhotosPublishedFile] = []
        do {
            for file in commits {
                try Task.checkCancellation()
                var pinned = stat()
                var current = stat()
                guard fstat(output, &pinned) == 0, lstat(directory.path, &current) == 0,
                      pinned.st_dev == current.st_dev, pinned.st_ino == current.st_ino else {
                    throw GrannyError(code: "protected_output_path",
                                     message: "Export directory changed during staging.",
                                      exitCode: .permissionOrGuardBlocked)
                }
                published.append(try publish(temp: file.temp, to: file.destination,
                                             in: output, overwrite: overwrite))
            }
        } catch {
            var rollbackFailed = false
            for file in published.reversed() where !file.rollback() { rollbackFailed = true }
            if rollbackFailed {
                throw GrannyError(code: "export_rollback_failed",
                                     message: "Inspect the export and backups in \(scratch.path).",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            throw error
        }
        return published.compactMap { file in
            guard let backup = file.backup, unlink(backup.path) != 0 else { return nil }
            return "Export committed. Could not remove backup at \(backup.path)."
        }
    }

    static func publish(temp: URL, to destination: URL, in directory: Int32, overwrite: Bool) throws -> Self {
        var staged = stat()
        guard lstat(temp.path, &staged) == 0 else { throw posixError(errno) }
        let name = destination.lastPathComponent
        var backup: URL?
        if renameatx_np(AT_FDCWD, temp.path, directory, name, UInt32(RENAME_EXCL)) != 0 {
            let reason = errno
            if reason == EEXIST && !overwrite { throw PhotosExportCoordinator.destinationExists(destination) }
            guard overwrite, reason == EEXIST || reason == ENOTSUP else { throw posixError(reason) }
            backup = try backUpExisting(name, in: directory, beside: temp)
            guard renameat(AT_FDCWD, temp.path, directory, name) == 0 else {
                let error = posixError(errno)
                if let backup { unlink(backup.path) }
                throw error
            }
        }
        return Self(directory: directory, name: name, backup: backup, device: staged.st_dev, inode: staged.st_ino)
    }

    private static func backUpExisting(_ name: String, in directory: Int32, beside temp: URL) throws -> URL? {
        let source = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if source < 0 && errno == ENOENT { return nil }
        guard source >= 0 else { throw posixError(errno) }
        defer { close(source) }
        var previous = stat()
        guard fstat(source, &previous) == 0, previous.st_mode & S_IFMT == S_IFREG else {
            throw GrannyError(code: "protected_output_path", message: "The export target must be a regular file.",
                              exitCode: .permissionOrGuardBlocked)
        }
        let backup = temp.deletingLastPathComponent().appendingPathComponent("backup-\(UUID().uuidString)")
        if linkat(directory, name, AT_FDCWD, backup.path, 0) == 0 { return backup }
        let copy = open(backup.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw posixError(errno) }
        defer { close(copy) }
        guard fcopyfile(source, copy, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
            let error = posixError(errno)
            unlink(backup.path)
            throw error
        }
        return backup
    }

    func rollback() -> Bool {
        var current = stat()
        guard fstatat(directory, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == device, current.st_ino == inode else { return false }
        if let backup { return renameat(AT_FDCWD, backup.path, directory, name) == 0 }
        return unlinkat(directory, name, 0) == 0
    }

    private static func posixError(_ code: Int32) -> GrannyError {
        GrannyError(code: "export_failed",
                   message: "Could not publish staged export: \(String(cString: strerror(code))).",
                    exitCode: .runtimeOrUncertainFailure)
    }
}
