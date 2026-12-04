import Darwin
import Foundation
import SmithCore

/// Process identity recorded for a spawned secondary `Messages.app` so stale cleanup never kills primary Messages.
public struct SecondaryMessagesProcessIdentity: Codable, Sendable, Equatable {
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
public struct SecondaryMessagesStateRecord: Codable, Sendable, Equatable {
    public let hostPid: Int32
    public let hostStartTime: Double?
    // The singular entry was written by earlier hosts.
    public let secondaryMessages: SecondaryMessagesProcessIdentity?
    public let secondaryProcesses: [SecondaryMessagesProcessIdentity]?
    public let updatedAt: String
    public let hostApplicationSerialNumber: String?
    public let primaryInstance: Bool?

    var ownedProcesses: [SecondaryMessagesProcessIdentity] {
        secondaryProcesses ?? secondaryMessages.map { [$0] } ?? []
    }

    public init(hostPid: Int32, secondaryMessages: SecondaryMessagesProcessIdentity?, updatedAt: String,
                hostApplicationSerialNumber: String? = nil, primaryInstance: Bool? = nil,
                secondaryProcesses: [SecondaryMessagesProcessIdentity]? = nil, hostStartTime: Double? = nil) {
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
public struct SecondaryMessagesPaths: Sendable, Equatable {
    public let socketURL: URL
    public let stateURL: URL

    public init(socketURL: URL, stateURL: URL) {
        self.socketURL = socketURL
        self.stateURL = stateURL
    }

    public static func `default`(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SecondaryMessagesPaths {
        let host = PermissionHostPaths.default(environment: environment)
        let journal = host.stateURL.deletingLastPathComponent()
            .appendingPathComponent("permission-host-messages.json", isDirectory: false)
        return SecondaryMessagesPaths(socketURL: host.socketURL, stateURL: journal)
    }

    /// Isolated ownership journal for `--direct` writes so they never interfere with a running Permission Host.
    public static func directProcessDefault(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SecondaryMessagesPaths {
        let host = PermissionHostPaths.default(environment: environment)
        let journal = host.stateURL.deletingLastPathComponent()
            .appendingPathComponent("permission-host-messages-direct-\(getpid()).json", isDirectory: false)
        return SecondaryMessagesPaths(socketURL: host.socketURL, stateURL: journal)
    }
}

/// Seam isolating macOS screen-lock checks, process table queries, and monotonic sleep from write-host logic.
public protocol SecondaryMessagesRuntime: Sendable {
    func cleanSecondaries(
        in state: SecondaryMessagesStateRecord, observedBeforeStop: [SecondaryMessagesProcessIdentity]
    ) throws
    func isScreenLocked() -> Bool
    func listMessagesProcesses() -> [SecondaryMessagesProcessIdentity]
    func terminateProcess(pid: Int32) -> Bool
    func now() -> Date
    func sleep(milliseconds: Int) async throws
}

public extension SecondaryMessagesRuntime {
    func cleanSecondaries(
        in state: SecondaryMessagesStateRecord, observedBeforeStop: [SecondaryMessagesProcessIdentity]
    ) throws {
        let owned = listMessagesProcesses().filter {
            $0.isSecondaryMessagesInstance && state.ownedProcesses.contains($0)
        }
        if owned.map({ terminateProcess(pid: $0.pid) }).contains(false) { throw POSIXError(.EBUSY) }
    }
}

extension SecondaryMessagesPaths {
    func readState() throws -> SecondaryMessagesStateRecord? {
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
        return try JSONDecoder().decode(SecondaryMessagesStateRecord.self, from: file.readToEnd() ?? Data())
    }

    func cleanSecondaries(
        runtime: any SecondaryMessagesRuntime, observedBeforeStop: [SecondaryMessagesProcessIdentity] = []
    ) throws {
        guard let state = try readState(), state.primaryInstance != true else { return }
        try runtime.cleanSecondaries(in: state, observedBeforeStop: observedBeforeStop)
    }

    func recoverState(runtime: any SecondaryMessagesRuntime, primaryInstance: Bool = false) throws {
        try cleanSecondaries(runtime: runtime)
        try record(secondaries: [], at: runtime.now(), primaryInstance: primaryInstance)
    }
}
