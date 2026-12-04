import Foundation
import SmithCore
@testable import CobbleMessages

/// Deterministic fixture runtime adapter for testing locked-screen, orphan-PID, and idle-expiry behavior.
final class FixtureSecondaryMessagesRuntime: SecondaryMessagesRuntime, @unchecked Sendable {
    private let lock = NSLock()
    var screenLocked: Bool {
        get { lock.withLock { screenLockedValue } }
        set { lock.withLock { screenLockedValue = newValue } }
    }
    private var screenLockedValue: Bool
    private var processesValue: [SecondaryMessagesProcessIdentity]
    private var terminatedPIDsValue: [Int32] = []
    private var nowValue: Date

    var terminatedPIDs: [Int32] { lock.withLock { terminatedPIDsValue } }

    init(
        screenLocked: Bool = false,
        processes: [SecondaryMessagesProcessIdentity] = [],
        now: Date = Date()
    ) {
        self.screenLockedValue = screenLocked
        self.processesValue = processes
        self.nowValue = now
    }

    func isScreenLocked() -> Bool {
        lock.withLock { screenLockedValue }
    }

    func listMessagesProcesses() -> [SecondaryMessagesProcessIdentity] {
        lock.withLock { processesValue }
    }

    func setProcesses(_ processes: [SecondaryMessagesProcessIdentity]) {
        lock.withLock { processesValue = processes }
    }

    func terminateProcess(pid: Int32) -> Bool {
        lock.withLock {
            terminatedPIDsValue.append(pid)
            processesValue.removeAll { $0.pid == pid }
            return true
        }
    }

    func now() -> Date {
        lock.withLock { nowValue }
    }

    func advance(seconds: TimeInterval) {
        lock.withLock { nowValue = nowValue.addingTimeInterval(seconds) }
    }

    func sleep(milliseconds: Int) async throws {
        if milliseconds > 0 {
            try await Task.sleep(for: .milliseconds(min(milliseconds, 10)))
        }
    }
}
