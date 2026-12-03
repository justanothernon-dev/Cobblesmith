import Darwin
import Foundation

public struct PermissionHostPaths: Sendable {
    public let socketURL: URL
    public let stateURL: URL
    let homeURL: URL?
    var directory: URL { socketURL.deletingLastPathComponent() }

    public init(socketURL: URL, stateURL: URL) {
        self.socketURL = socketURL
        self.stateURL = stateURL
        homeURL = nil
    }

    private init(home: URL) {
        homeURL = home
        let directory = home.appendingPathComponent(".local/state/granny", isDirectory: true)
        socketURL = directory.appendingPathComponent("permission-host.sock")
        stateURL = directory.appendingPathComponent("permission-host.json")
    }

    public static func `default`(environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        Self(home: GrannyPaths.homeDirectoryURL(environment: environment))
    }

    private func openDirectory(create: Bool) throws -> Int32 {
        if let homeURL {
            var parent = open(homeURL.path, O_DIRECTORY | O_RDONLY | O_CLOEXEC)
            guard parent >= 0 else { throw PermissionHostSocket.failure() }
            for name in [".local", "state", "granny"] {
                if create, mkdirat(parent, name, 0o700) != 0, errno != EEXIST {
                    let error = PermissionHostSocket.failure()
                    close(parent)
                    throw error
                }
                let child = openat(parent, name, O_DIRECTORY | O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                let error = PermissionHostSocket.failure()
                close(parent)
                guard child >= 0 else { throw error }
                parent = child
            }
            return parent
        }
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let parent = open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw PermissionHostSocket.failure() }
        return parent
    }

    func openOwnedDirectory(create: Bool) throws -> Int32 {
        let descriptor = try openDirectory(create: create)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid() else {
            close(descriptor)
            throw POSIXError(.EPERM)
        }
        return descriptor
    }

    func remove(_ url: URL, type: mode_t) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw PermissionHostSocket.failure()
        }
        guard info.st_mode & S_IFMT == type else { throw POSIXError(.EEXIST) }
        guard unlink(url.path) == 0 else { throw PermissionHostSocket.failure() }
    }
}

package enum ProcessInspection {
    package static func startTimeMicroseconds(_ pid: pid_t) -> Int64? {
        var info = kinfo_proc()
        var size = MemoryLayout.size(ofValue: info)
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 1, sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_starttime
        return Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
    }

    package static func process(_ pid: pid_t, holdsPath path: String) -> Bool {
        pidsHoldingPath(path).contains(pid)
    }

    package static func anyProcessHoldsPath(_ path: String) -> Bool {
        !pidsHoldingPath(path).isEmpty
    }

    private static func pidsHoldingPath(_ path: String) -> [pid_t] {
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, nil, 0)
        guard size > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride)
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, &pids, size)
        guard bytes > 0 else { return [] }
        return Array(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride))
    }
}

public struct PermissionHostStateRecord: Codable, Sendable {
    public let hostPid: pid_t
    public let hostStartTime: Int64
    public let buildCommit: String
    let instance: UUID

    static func startTime(_ pid: pid_t) -> Int64? {
        ProcessInspection.startTimeMicroseconds(pid)
    }

    func signalVerifiedOwner(paths: PermissionHostPaths, signal: Int32 = SIGTERM) throws {
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard hostPid > 1, hostPid != getpid(),
              proc_name(hostPid, &name, UInt32(name.count)) > 0, name.starts(with: "granny".utf8CString)
        else { throw GrannyError.permissionHostBusy }
        guard ProcessInspection.process(hostPid, holdsPath: paths.directory.path) else {
            throw GrannyError.permissionHostBusy
        }
        // Verify both the directory ownership and the Unix socket's kernel peer before signalling.
        guard let peer = try? PermissionHostSocket.connected(to: paths.socketURL, nonblocking: true),
              peer.processID == hostPid, Self.startTime(hostPid) == hostStartTime else {
            throw GrannyError.permissionHostBusy
        }
        guard kill(hostPid, signal) == 0 || errno == ESRCH else { throw PermissionHostSocket.failure() }
    }
}
