import Darwin
import Foundation
import GrannyCore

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
            rollback(committed)
            throw error
        }
    }

    /// Restores each committed destination in reverse order only if its current inode still matches ours.
    static func rollback(_ committed: [CommittedFile]) {
        for entry in committed.reversed() {
            let stillOurs = entry.publishedIdentity != nil
                && fileIdentity(of: entry.destination) == entry.publishedIdentity
            if stillOurs {
                if let backup = entry.backup {
                    if Darwin.rename(backup.path, entry.destination.path) != 0 {
                        _ = Darwin.unlink(entry.destination.path)
                        _ = Darwin.rename(backup.path, entry.destination.path)
                    }
                    continue
                }
                _ = Darwin.unlink(entry.destination.path)
            } else if let backup = entry.backup {
                _ = Darwin.unlink(backup.path)
            }
        }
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
                .appendingPathComponent(".granny-backup-\(UUID().uuidString).tmp")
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

    private static func exportError(_ message: String) -> GrannyError {
        GrannyError(code: "export_failed", message: message, exitCode: .runtimeOrUncertainFailure)
    }
}
