import Darwin
import Foundation
import SmithCore

/// Process identity recorded for a spawned secondary `Messages.app` so stale cleanup never kills primary Messages.
public struct WriteHostProcessIdentity: Codable, Sendable, Equatable {
    public let pid: Int32
    public let startTimeEpochSeconds: Double
    public let isSecondaryMessagesInstance: Bool

    public init(pid: Int32, startTimeEpochSeconds: Double, isSecondaryMessagesInstance: Bool) {
        self.pid = pid
        self.startTimeEpochSeconds = startTimeEpochSeconds
        self.isSecondaryMessagesInstance = isSecondaryMessagesInstance
    }
}

/// Persisted Permission Host Messages ownership journal (`permission-host-messages.json`).
public struct WriteHostStateRecord: Codable, Sendable, Equatable {
    public let hostPid: Int32
    public let hostStartTime: Double?
    // The singular entry was written by earlier hosts.
    public let secondaryMessages: WriteHostProcessIdentity?
    public let secondaryProcesses: [WriteHostProcessIdentity]?
    public let updatedAt: String
    public let hostApplicationSerialNumber: String?
    public let primaryInstance: Bool?

    var ownedProcesses: [WriteHostProcessIdentity] {
        secondaryProcesses ?? secondaryMessages.map { [$0] } ?? []
    }

    public init(hostPid: Int32, secondaryMessages: WriteHostProcessIdentity?, updatedAt: String,
                hostApplicationSerialNumber: String? = nil, primaryInstance: Bool? = nil,
                secondaryProcesses: [WriteHostProcessIdentity]? = nil, hostStartTime: Double? = nil) {
        self.hostStartTime = hostStartTime
        self.secondaryProcesses = secondaryProcesses
        self.hostApplicationSerialNumber = hostApplicationSerialNumber
        self.primaryInstance = primaryInstance
        self.hostPid = hostPid
        self.secondaryMessages = secondaryMessages
        self.updatedAt = updatedAt
    }
}

/// Socket and ownership journal locations for the Permission Host's Messages runtime.
public struct WriteHostPaths: Sendable, Equatable {
    public let socketURL: URL
    public let stateURL: URL

    public init(socketURL: URL, stateURL: URL) {
        self.socketURL = socketURL
        self.stateURL = stateURL
    }

    public static func `default`(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> WriteHostPaths {
        let host = PermissionHostPaths.default(environment: environment)
        let journal = host.stateURL.deletingLastPathComponent()
            .appendingPathComponent("permission-host-messages.json", isDirectory: false)
        return WriteHostPaths(socketURL: host.socketURL, stateURL: journal)
    }

    /// Isolated ownership journal for `--direct` writes so they never interfere with a running Permission Host.
    public static func directProcessDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> WriteHostPaths {
        let host = PermissionHostPaths.default(environment: environment)
        let journal = host.stateURL.deletingLastPathComponent()
            .appendingPathComponent("permission-host-messages-direct-\(getpid()).json", isDirectory: false)
        return WriteHostPaths(socketURL: host.socketURL, stateURL: journal)
    }
}

/// Seam isolating macOS screen-lock checks, process table queries, and monotonic sleep from write-host logic.
public protocol WriteHostRuntime: Sendable {
    func isScreenLocked() -> Bool
    func listMessagesProcesses() -> [WriteHostProcessIdentity]
    func terminateProcess(pid: Int32) -> Bool
    func now() -> Date
    func sleep(milliseconds: Int) async throws
}

extension WriteHostPaths {
    func readState() throws -> WriteHostStateRecord? {
        let descriptor = open(stateURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else {
            throw POSIXError(.EPERM)
        }
        return try JSONDecoder().decode(WriteHostStateRecord.self, from: file.readToEnd() ?? Data())
    }

    func cleanSecondaries(
        runtime: any WriteHostRuntime, observedBeforeStop: [WriteHostProcessIdentity] = []
    ) throws {
        guard let state = try readState(), state.primaryInstance != true else { return }
        if let live = runtime as? LiveWriteHostRuntime {
            try live.terminateSecondaries(observedBeforeStop: observedBeforeStop)
            return
        }
        let owned = runtime.listMessagesProcesses().filter {
            $0.isSecondaryMessagesInstance && state.ownedProcesses.contains($0)
        }
        if owned.map({ runtime.terminateProcess(pid: $0.pid) }).contains(false) { throw POSIXError(.EBUSY) }
    }

    func recoverState(runtime: any WriteHostRuntime, primaryInstance: Bool = false) throws {
        try cleanSecondaries(runtime: runtime)
        try record(secondaries: [], at: runtime.now(), primaryInstance: primaryInstance)
    }
}
