import AppKit
import Darwin
import Foundation
import GrannyCore

struct RunningMessagesApplication: Sendable, Equatable {
    let pid: Int32
    let startTimeEpochSeconds: Double
    let isRegularActivationPolicy: Bool
}

enum OrphanLockAcquisition {
    case acquired(Int32)
    case absent
    case busy
    case failed(POSIXError)
}

struct MessagesProcessProbe: Sendable {
    static let lockTimeSkewGraceSeconds: TimeInterval = 1

    var runningApplications: @Sendable () -> [RunningMessagesApplication]
    var application: @Sendable (Int32) -> RunningMessagesApplication?
    var startTime: @Sendable (Int32) -> Double?
    var processHoldsPath: @Sendable (Int32, String) -> Bool
    var anyProcessHoldsPath: @Sendable (String) -> Bool
    var signalProcess: @Sendable (Int32, Int32) -> Int32
    var currentPID: @Sendable () -> Int32
    var currentUID: @Sendable () -> uid_t
    var now: @Sendable () -> Date
    var lockDirectoryURL: URL
    var pollSleepSeconds: TimeInterval

    static let live = MessagesProcessProbe(
        runningApplications: {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS").compactMap { app in
                let pid = app.processIdentifier
                guard let start = LiveWriteHostRuntime.startTime(pid) else { return nil }
                return RunningMessagesApplication(
                    pid: pid,
                    startTimeEpochSeconds: start,
                    isRegularActivationPolicy: app.activationPolicy == .regular
                )
            }
        },
        application: { pid in
            guard let app = NSRunningApplication(processIdentifier: pid),
                  app.bundleIdentifier == "com.apple.MobileSMS",
                  let start = LiveWriteHostRuntime.startTime(pid) else {
                return nil
            }
            return RunningMessagesApplication(
                pid: pid,
                startTimeEpochSeconds: start,
                isRegularActivationPolicy: app.activationPolicy == .regular
            )
        },
        startTime: { LiveWriteHostRuntime.startTime($0) },
        processHoldsPath: { ProcessInspection.process($0, holdsPath: $1) },
        anyProcessHoldsPath: { ProcessInspection.anyProcessHoldsPath($0) },
        signalProcess: { pid, signal in kill(pid, signal) == 0 ? 0 : errno },
        currentPID: { getpid() },
        currentUID: { getuid() },
        now: { Date() },
        lockDirectoryURL: URL(fileURLWithPath: "/private/tmp", isDirectory: true),
        pollSleepSeconds: 0.05
    )

    func lockFilePath(forMessagesPID pid: Int32) -> String {
        lockDirectoryURL
            .appendingPathComponent("beeper-imessage-messages-\(pid)-\(currentUID()).lock", isDirectory: false)
            .path
    }

    /// Passively checks whether a Beeper lock file exists for `pid`, belongs to this process generation,
    /// and has zero open descriptors in any live process — taking no `flock` so Beeper leases never race.
    func hasPassiveUnleasedOrphanLock(forMessagesPID pid: Int32, processStartTime: Double) -> Bool {
        let path = lockFilePath(forMessagesPID: pid)
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == currentUID(),
              Self.modificationTime(info) >= processStartTime - Self.lockTimeSkewGraceSeconds else {
            return false
        }
        return !anyProcessHoldsPath(path)
    }

    /// Acquires a nonblocking exclusive `flock` on Beeper's per-PID lock file without unlinking it
    /// (preserving Beeper's shared-inode contract). Caller must close the returned descriptor.
    func acquireUnleasedOrphanLock(
        forMessagesPID pid: Int32,
        minimumModTime: Double?
    ) -> OrphanLockAcquisition {
        let path = lockFilePath(forMessagesPID: pid)
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            let err = errno
            if err == ENOENT || err == ELOOP || err == ENOTDIR { return .absent }
            return .failed(POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO))
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            let err = errno
            close(descriptor)
            return .failed(POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO))
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == currentUID() else {
            close(descriptor)
            return .absent
        }
        if let minimumModTime,
           Self.modificationTime(info) < minimumModTime - Self.lockTimeSkewGraceSeconds {
            close(descriptor)
            return .absent
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            let err = errno
            close(descriptor)
            if err == EWOULDBLOCK { return .busy }
            return .failed(POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO))
        }
        return .acquired(descriptor)
    }

    private static func modificationTime(_ info: stat) -> Double {
        Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
    }
}
