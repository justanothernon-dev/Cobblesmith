import Foundation
import GrannyCore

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

/// Persisted warm write host metadata stored in `~/.local/state/granny/messages-write-host.json`.
public struct WriteHostStateRecord: Codable, Sendable, Equatable {
    public let hostPid: Int32
    public let secondaryMessages: WriteHostProcessIdentity?
    public let updatedAt: String
    public let hostApplicationSerialNumber: String?
    public let primaryInstance: Bool?

    public init(hostPid: Int32, secondaryMessages: WriteHostProcessIdentity?, updatedAt: String,
                hostApplicationSerialNumber: String? = nil, primaryInstance: Bool? = nil) {
        self.hostApplicationSerialNumber = hostApplicationSerialNumber
        self.primaryInstance = primaryInstance
        self.hostPid = hostPid
        self.secondaryMessages = secondaryMessages
        self.updatedAt = updatedAt
    }
}

/// Socket and state file locations for the on-demand warm write host.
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
        let dir = GrannyPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent(".local/state/granny", isDirectory: true)
        return WriteHostPaths(
            socketURL: dir.appendingPathComponent("messages-write-host.sock", isDirectory: false),
            stateURL: dir.appendingPathComponent("messages-write-host.json", isDirectory: false)
        )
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

/// Deterministic fixture runtime adapter for testing locked-screen, orphan-PID, and idle-expiry behavior.
public final class FixtureWriteHostRuntime: WriteHostRuntime, @unchecked Sendable {
    private let lock = NSLock()
    public var screenLocked: Bool {
        get { lock.withLock { screenLockedValue } }
        set { lock.withLock { screenLockedValue = newValue } }
    }
    private var screenLockedValue: Bool
    private var processesValue: [WriteHostProcessIdentity]
    private var terminatedPIDsValue: [Int32] = []
    private var nowValue: Date

    public var terminatedPIDs: [Int32] { lock.withLock { terminatedPIDsValue } }

    public init(
        screenLocked: Bool = false,
        processes: [WriteHostProcessIdentity] = [],
        now: Date = Date()
    ) {
        self.screenLockedValue = screenLocked
        self.processesValue = processes
        self.nowValue = now
    }

    public func isScreenLocked() -> Bool {
        lock.withLock { screenLockedValue }
    }

    public func listMessagesProcesses() -> [WriteHostProcessIdentity] {
        lock.withLock { processesValue }
    }

    public func setProcesses(_ processes: [WriteHostProcessIdentity]) {
        lock.withLock { processesValue = processes }
    }

    public func terminateProcess(pid: Int32) -> Bool {
        lock.withLock {
            terminatedPIDsValue.append(pid)
            processesValue.removeAll { $0.pid == pid }
            return true
        }
    }

    public func now() -> Date {
        lock.withLock { nowValue }
    }

    public func advance(seconds: TimeInterval) {
        lock.withLock { nowValue = nowValue.addingTimeInterval(seconds) }
    }

    public func sleep(milliseconds: Int) async throws {
        if milliseconds > 0 {
            try await Task.sleep(for: .milliseconds(min(milliseconds, 10)))
        }
    }
}

extension WriteHostPaths {
    func recoverState(runtime: any WriteHostRuntime, primaryInstance: Bool = false) throws {
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let data = try Data(contentsOf: stateURL)
            let state = try JSONDecoder().decode(WriteHostStateRecord.self, from: data)
            if let recorded = state.secondaryMessages, recorded.isSecondaryMessagesInstance,
               let match = runtime.listMessagesProcesses().first(where: {
                   $0.pid == recorded.pid && $0.isSecondaryMessagesInstance &&
                   abs($0.startTimeEpochSeconds - recorded.startTimeEpochSeconds) < 1
               }) {
                guard runtime.terminateProcess(pid: match.pid) else { throw POSIXError(.EBUSY) }
            } else if state.primaryInstance == false, state.secondaryMessages == nil,
                      let priorASN = state.hostApplicationSerialNumber,
                      let live = runtime as? LiveWriteHostRuntime {
                // Only non-primary hosts ever launch a secondary Messages instance.
                try live.terminateOrphanSecondary(parentASN: priorASN)
            }
        }
        // Never record parentASN in primary mode so crash recovery can never touch primary Messages.app.
        let parentASN = primaryInstance ? nil : (runtime as? LiveWriteHostRuntime)?.currentHostApplicationSerialNumber()
        try record(secondary: nil, at: runtime.now(), parent: parentASN, primaryInstance: primaryInstance)
    }
}
