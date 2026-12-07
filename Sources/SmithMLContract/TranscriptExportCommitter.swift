import Darwin
import Foundation
import SmithCore

/// Atomic POSIX staging-to-destination committer with hardlink backups and inode-verified rollback.
enum TranscriptExportCommitter {
    struct StagedFile {
        let temp: URL
        let destination: URL
    }

    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
    }

    struct CommittedFile {
        let destination: URL
        let backup: URL?
        let publishedIdentity: FileIdentity?
    }

    /// Publishes staged temp files via atomic `rename(2)`, keeping hardlink backups until every target succeeds.
    /// On failure, restores only destinations whose current inode still matches what this commit published.
    static func commit(_ staged: [StagedFile]) throws {
        var committed: [CommittedFile] = []
        do {
            for entry in staged {
                let published = try publishOne(entry)
                committed.append(published)
            }
            for entry in committed {
                if let backup = entry.backup {
                    _ = Darwin.unlink(backup.path)
                }
            }
        } catch {
            try rollback(committed)
            throw error
        }
    }

    /// Restores each committed destination in reverse order only if its current inode still matches ours.
    /// A failed restore keeps the published file and the backup in place and throws `export_failed` naming the backup.
    static func rollback(_ committed: [CommittedFile]) throws {
        var unrestored: [String] = []
        for entry in committed.reversed() {
            let stillOurs = entry.publishedIdentity != nil
                && fileIdentity(of: entry.destination) == entry.publishedIdentity
            if stillOurs {
                if let backup = entry.backup {
                    if Darwin.rename(backup.path, entry.destination.path) != 0 {
                        let reason = String(cString: strerror(errno))
                        unrestored.append(
                            "\(entry.destination.path) (previous version kept at \(backup.path): \(reason))"
                        )
                    }
                    continue
                }
                if Darwin.unlink(entry.destination.path) != 0 && errno != ENOENT {
                    let reason = String(cString: strerror(errno))
                    unrestored.append("\(entry.destination.path) (could not remove the published file: \(reason))")
                }
            } else if let backup = entry.backup {
                _ = Darwin.unlink(backup.path)
            }
        }
        guard !unrestored.isEmpty else { return }
        throw SmithError(
            code: "export_failed",
            message: "Export failed and could not restore " + unrestored.joined(separator: "; ") + ".",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: false,
            hint: "Inspect the published file and move the backup back before retrying."
        )
    }

    static func fileIdentity(of url: URL) -> FileIdentity? {
        var info = stat()
        guard Darwin.lstat(url.path, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    private static func publishOne(_ entry: StagedFile) throws -> CommittedFile {
        guard let tempIdentity = fileIdentity(of: entry.temp) else {
            throw exportError("Staged export file missing at \(entry.temp.path).")
        }
        var backup: URL?
        if fileIdentity(of: entry.destination) != nil {
            let backupURL = entry.destination.deletingLastPathComponent()
                .appendingPathComponent(".cobble-backup-\(UUID().uuidString).tmp")
            if Darwin.link(entry.destination.path, backupURL.path) == 0 {
                backup = backupURL
            } else {
                do {
                    try FileManager.default.copyItem(at: entry.destination, to: backupURL)
                    backup = backupURL
                } catch {
                    throw exportError("Could not back up \(entry.destination.path): \(error.localizedDescription)")
                }
            }
        }
        if Darwin.rename(entry.temp.path, entry.destination.path) != 0 {
            let reason = String(cString: strerror(errno))
            if let backup { _ = Darwin.unlink(backup.path) }
            throw exportError("Could not publish \(entry.destination.path): \(reason)")
        }
        return CommittedFile(destination: entry.destination, backup: backup, publishedIdentity: tempIdentity)
    }

    private static func exportError(_ message: String) -> SmithError {
        SmithError(code: "export_failed", message: message, exitCode: .runtimeOrUncertainFailure)
    }
}
