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

public final class LiveWriteHostRuntime: WriteHostRuntime, Sendable {
    private let paths: WriteHostPaths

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
        let recorded = state?.secondaryMessages
        return processes { process, start in
            guard recorded?.pid == process, recorded?.startTimeEpochSeconds == start,
                  recorded?.isSecondaryMessagesInstance == true, let parent = state?.hostApplicationSerialNumber
            else { return false }
            return self.serialNumber("parentASN", pid: process) == parent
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

    /// Terminates any secondary Messages process launched by the current write host via LaunchServices.
    func terminateCurrentHostSecondaries() throws {
        guard let currentASN = currentHostApplicationSerialNumber() else { return }
        try terminateOrphanSecondary(parentASN: currentASN)
    }

    /// Terminates any secondary Messages process whose LaunchServices `parentASN` proves it was spawned
    /// by a previous dead write host that crashed before persisting `secondaryMessages`.
    func terminateOrphanSecondary(parentASN: String) throws {
        let orphans = processes { _, _ in false }.filter { process in
            serialNumber("parentASN", pid: process.pid) == parentASN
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

    /// A PID difference alone could be an unrelated Messages launch. Require LaunchServices attribution as well.
    private func recordNewSecondary(excluding previous: Set<Int32>) throws {
        let recorded = recordedState()?.secondaryMessages
        let candidates = processes { _, _ in false }.filter {
            !previous.contains($0.pid) &&
            ($0.pid != recorded?.pid || $0.startTimeEpochSeconds != recorded?.startTimeEpochSeconds)
        }
        guard !candidates.isEmpty, let parent = serialNumber("ASN", pid: getpid()) else { return }
        let owned = candidates.filter { serialNumber("parentASN", pid: $0.pid) == parent }
        guard owned.count == 1, let process = owned.first, Self.startTime(process.pid) == process.startTimeEpochSeconds
        else { return }
        try paths.record(secondary: .init(pid: process.pid, startTimeEpochSeconds: process.startTimeEpochSeconds,
                                          isSecondaryMessagesInstance: true), at: now(), parent: parent)
    }

    private func serialNumber(_ key: String, pid: Int32) -> String? {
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
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let serial = value?.split(separator: "=").last, serial.hasPrefix("ASN:0x") else { return nil }
        return String(serial)
    }
}
