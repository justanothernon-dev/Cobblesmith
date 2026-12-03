import AppKit
import Darwin
import Foundation
import GrannyCore

struct RunningMessagesApplication: Sendable, Equatable {
    let pid: Int32
    let startTimeEpochSeconds: Double
    let isRegularActivationPolicy: Bool
}

struct OrphanLockLease {
    let descriptor: Int32
    let info: stat
    let path: String
}

struct MessagesProcessProbe: Sendable {
    var runningApplications: @Sendable () -> [RunningMessagesApplication]
    var application: @Sendable (Int32) -> RunningMessagesApplication?
    var startTime: @Sendable (Int32) -> Double?
    var processHoldsPath: @Sendable (Int32, String) -> Bool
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

    func acquireUnleasedOrphanLock(forMessagesPID pid: Int32) -> OrphanLockLease? {
        let path = lockFilePath(forMessagesPID: pid)
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == currentUID() else {
            close(descriptor)
            return nil
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            close(descriptor)
            return nil
        }
        return OrphanLockLease(descriptor: descriptor, info: info, path: path)
    }

    func unlinkVerifiedLock(_ lease: OrphanLockLease) {
        var current = stat()
        guard lstat(lease.path, &current) == 0,
              current.st_ino == lease.info.st_ino,
              current.st_dev == lease.info.st_dev else {
            return
        }
        _ = unlink(lease.path)
    }
}
