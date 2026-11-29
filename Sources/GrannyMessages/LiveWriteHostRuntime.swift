import AppKit
import CoreGraphics
import Darwin
import Foundation
import GrannyCore

extension WriteHostPaths {
    func record(
        secondary: WriteHostProcessIdentity?, at date: Date,
        parent: String? = nil, primaryInstance: Bool = false
    ) throws {
        let record = WriteHostStateRecord(hostPid: getpid(), secondaryMessages: secondary,
                                          updatedAt: ISO8601DateFormatter().string(from: date),
                                          hostApplicationSerialNumber: parent, primaryInstance: primaryInstance)
        try JSONEncoder().encode(record).write(to: stateURL, options: .atomic)
    }
}

public final class LiveWriteHostRuntime: WriteHostRuntime, @unchecked Sendable {
    private let paths: WriteHostPaths
    private let ownedLock = NSLock()
    private var ownedSecondary: WriteHostProcessIdentity?

    public init(paths: WriteHostPaths = .default()) { self.paths = paths }

    public func isScreenLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    public func now() -> Date { Date() }

    public func sleep(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    private func recordedState() -> WriteHostStateRecord? {
        guard let data = try? Data(contentsOf: paths.stateURL) else { return nil }
        return try? JSONDecoder().decode(WriteHostStateRecord.self, from: data)
    }

    public func listMessagesProcesses() -> [WriteHostProcessIdentity] {
        let state = recordedState()
        let recorded = state?.secondaryMessages ?? ownedLock.withLock { ownedSecondary }
        return processes { process, start in
            guard recorded?.pid == process, recorded?.startTimeEpochSeconds == start,
                  recorded?.isSecondaryMessagesInstance == true
            else { return false }
            return self.isSuppressedSecondary(pid: process)
        }
    }

    private func processes(secondary: (Int32, Double) -> Bool) -> [WriteHostProcessIdentity] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS").compactMap { app in
            let process = app.processIdentifier
            guard let start = Self.startTime(process) else { return nil }
            return .init(pid: process, startTimeEpochSeconds: start,
                         isSecondaryMessagesInstance: secondary(process, start))
        }
    }

    private func messagesPIDs() -> Set<Int32> {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS")
        return Set(applications.map(\.processIdentifier))
    }

    func currentHostApplicationSerialNumber() -> String? {
        serialNumber("ASN", pid: getpid())
    }

    /// Terminates any in-memory tracked secondary Messages instance even if persisting state.json failed.
    func terminateCurrentHostSecondaries() throws {
        if let tracked = ownedLock.withLock({ ownedSecondary }),
           Self.startTime(tracked.pid) == tracked.startTimeEpochSeconds,
           isSuppressedSecondary(pid: tracked.pid) {
            guard terminateVerifiedProcess(pid: tracked.pid, expectedStartTime: tracked.startTimeEpochSeconds) else {
                throw POSIXError(.EBUSY)
            }
            ownedLock.withLock { ownedSecondary = nil }
        }
        if let currentASN = currentHostApplicationSerialNumber() {
            try terminateOrphanSecondary(parentASN: currentASN)
        }
    }

    /// Terminates any Dock-suppressed secondary Messages process whose LaunchServices `parentASN` matches.
    func terminateOrphanSecondary(parentASN: String) throws {
        let orphans = processes { _, _ in false }.filter { process in
            isSuppressedSecondary(pid: process.pid) && serialNumber("parentASN", pid: process.pid) == parentASN
        }
        for orphan in orphans {
            guard Self.startTime(orphan.pid) == orphan.startTimeEpochSeconds else { continue }
            guard terminateVerifiedProcess(pid: orphan.pid, expectedStartTime: orphan.startTimeEpochSeconds) else {
                throw POSIXError(.EBUSY)
            }
        }
    }

    /// Persist ownership during a cold launch, even if the host later dies waiting for Beeper's readback.
    func trackSecondaryLaunches() -> @Sendable () -> Void {
        let before = messagesPIDs()
        let queue = DispatchQueue(label: "granny.messages.secondary")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let inspect: @Sendable () -> Void = {
            do {
                try self.recordNewSecondary(excluding: before)
            } catch {
                FileHandle.standardError.write(Data("Unable to persist secondary Messages identity: \(error)\n".utf8))
            }
        }
        timer.setEventHandler(handler: inspect)
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
        timer.resume()
        return {
            timer.cancel()
            queue.sync(execute: inspect)
        }
    }

    private static func startTime(_ process: pid_t) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout.size(ofValue: info)
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, process]
        guard process > 0, sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let time = info.kp_proc.p_starttime
        return Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000
    }

    public func terminateProcess(pid: Int32) -> Bool {
        guard let owned = listMessagesProcesses().first(where: { $0.pid == pid && $0.isSecondaryMessagesInstance })
        else { return false }
        return terminateVerifiedProcess(pid: pid, expectedStartTime: owned.startTimeEpochSeconds)
    }

    private func terminateVerifiedProcess(pid: Int32, expectedStartTime: Double) -> Bool {
        guard Self.startTime(pid) == expectedStartTime else { return false }
        guard kill(pid, SIGTERM) == 0 else { return errno == ESRCH }
        for _ in 0..<20 {
            if Self.startTime(pid) != expectedStartTime { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard Self.startTime(pid) == expectedStartTime else { return true }
        return kill(pid, SIGKILL) == 0 || errno == ESRCH
    }

    /// Secondary Messages instances launched by Beeper are Dock-suppressed (`ApplicationType` is `"UIElement"` or
    /// `"invalid"`, never `"Foreground"`) and launched via `NSWorkspace.openApplication` (where `LSParentASN` is null).
    private func recordNewSecondary(excluding previous: Set<Int32>) throws {
        // Keep our existing live secondary instead of adopting another client's secondary launched concurrently.
        if let existing = recordedState()?.secondaryMessages ?? ownedLock.withLock({ ownedSecondary }),
           existing.isSecondaryMessagesInstance,
           Self.startTime(existing.pid) == existing.startTimeEpochSeconds,
           isSuppressedSecondary(pid: existing.pid) {
            return
        }
        let recorded = recordedState()?.secondaryMessages
        let candidates = processes { _, _ in false }.filter {
            !previous.contains($0.pid) &&
            ($0.pid != recorded?.pid || $0.startTimeEpochSeconds != recorded?.startTimeEpochSeconds)
        }
        let owned = candidates.filter { isSuppressedSecondary(pid: $0.pid) }
        guard owned.count == 1, let process = owned.first, Self.startTime(process.pid) == process.startTimeEpochSeconds
        else { return }
        let identity = WriteHostProcessIdentity(
            pid: process.pid, startTimeEpochSeconds: process.startTimeEpochSeconds, isSecondaryMessagesInstance: true
        )
        ownedLock.withLock { ownedSecondary = identity }
        try paths.record(secondary: identity, at: now(), parent: currentHostApplicationSerialNumber())
    }

    private func isSuppressedSecondary(pid: Int32) -> Bool {
        guard let type = appInfoValue("ApplicationType", pid: pid) else { return false }
        return type == "invalid" || type == "UIElement"
    }

    private func serialNumber(_ key: String, pid: Int32) -> String? {
        guard let value = appInfoValue(key, pid: pid), value.hasPrefix("ASN:0x") else { return nil }
        return value
    }

    private func appInfoValue(_ key: String, pid: Int32) -> String? {
        let command = Process()
        let pipe = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/lsappinfo")
        command.arguments = ["info", "-only", key, String(pid)]
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        guard (try? command.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { return nil }
        let line = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = line?.split(separator: "=", maxSplits: 1).last else { return nil }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return trimmed.isEmpty || trimmed == "[ NULL ]" ? nil : trimmed
    }
}
