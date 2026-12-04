import AppKit
import Darwin
import Foundation
import SmithCore

struct RunningMessagesApplication: Sendable, Equatable {
    static let bundleIdentifier = "com.apple.MobileSMS"

    let pid: Int32
    let startTimeEpochSeconds: Double
    let isRegularActivationPolicy: Bool

    init(pid: Int32, startTimeEpochSeconds: Double, isRegularActivationPolicy: Bool) {
        self.pid = pid
        self.startTimeEpochSeconds = startTimeEpochSeconds
        self.isRegularActivationPolicy = isRegularActivationPolicy
    }

    init?(_ app: NSRunningApplication) {
        guard app.bundleIdentifier == Self.bundleIdentifier else { return nil }
        let pid = app.processIdentifier
        guard let start = LiveSecondaryMessagesRuntime.startTime(pid) else { return nil }
        self.pid = pid
        self.startTimeEpochSeconds = start
        self.isRegularActivationPolicy = app.activationPolicy == .regular
    }

    func identity(secondary: Bool) -> SecondaryMessagesProcessIdentity {
        SecondaryMessagesProcessIdentity(
            pid: pid,
            startTimeEpochSeconds: startTimeEpochSeconds,
            isSecondaryMessagesInstance: secondary
        )
    }
}

enum OrphanLockAcquisition {
    case acquired(Int32)
    case absent
    case busy
    case failed(POSIXError)
}

struct MessagesProcessProbe: Sendable {
    /// Allows small wall-clock skew between `p_starttime` and Beeper creating its lock file right after launch.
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
            NSRunningApplication.runningApplications(withBundleIdentifier: RunningMessagesApplication.bundleIdentifier)
                .compactMap(RunningMessagesApplication.init)
        },
        application: { pid in
            NSRunningApplication(processIdentifier: pid).flatMap(RunningMessagesApplication.init)
        },
        startTime: { LiveSecondaryMessagesRuntime.startTime($0) },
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
              isValidLockStat(info, minimumModTime: processStartTime) else {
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
            return [ENOENT, ELOOP, ENOTDIR].contains(err) ? .absent : .failed(Self.posixError(err))
        }
        var keepOpen = false
        defer { if !keepOpen { close(descriptor) } }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failed(Self.posixError(errno)) }
        guard isValidLockStat(info, minimumModTime: minimumModTime) else { return .absent }

        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            let err = errno
            return err == EWOULDBLOCK ? .busy : .failed(Self.posixError(err))
        }
        keepOpen = true
        return .acquired(descriptor)
    }

    private func isValidLockStat(_ info: stat, minimumModTime: Double?) -> Bool {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == currentUID() else { return false }
        guard let minimumModTime else { return true }
        let modTime = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return modTime >= minimumModTime - Self.lockTimeSkewGraceSeconds
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
