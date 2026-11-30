import AppKit
import CoreGraphics
import Darwin
import Foundation
import GrannyCore

extension WriteHostPaths {
    func record(
        secondaries: [WriteHostProcessIdentity], at date: Date,
        parent: String? = nil, primaryInstance: Bool = false
    ) throws {
        let record = WriteHostStateRecord(hostPid: getpid(), secondaryMessages: nil,
                                          updatedAt: ISO8601DateFormatter().string(from: date),
                                          hostApplicationSerialNumber: parent, primaryInstance: primaryInstance,
                                          secondaryProcesses: secondaries,
                                          hostStartTime: LiveWriteHostRuntime.startTime(getpid()))
        try JSONEncoder().encode(record).write(to: stateURL, options: .atomic)
    }
}

public final class LiveWriteHostRuntime: WriteHostRuntime, @unchecked Sendable {
    private let paths: WriteHostPaths
    private let ownedLock = NSLock()
    private var disposing = false
    private var journalNeedsWrite = false
    private var ownedSecondaries: [WriteHostProcessIdentity] = []
    private var hostSerialNumber: String?

    public init(paths: WriteHostPaths = .default()) { self.paths = paths }

    /// Separate ownership journal for the unified host while legacy/direct write hosts still coexist.
    public static func permissionHostRuntime() -> LiveWriteHostRuntime {
        let host = PermissionHostPaths.default()
        let journal = host.stateURL.deletingLastPathComponent().appendingPathComponent("permission-host-messages.json")
        return LiveWriteHostRuntime(paths: .init(socketURL: host.socketURL, stateURL: journal))
    }

    public func cleanOwnershipJournal() throws {
        let state = try paths.readState()
        let recorded = (state?.ownedProcesses ?? []) + ownedLock.withLock { ownedSecondaries }
        guard state != nil || !recorded.isEmpty else { return }
        // If the recorded process is still alive but its identity cannot be verified, keep the journal for retry.
        let live = listMessagesProcesses()
        for process in recorded where Self.startTime(process.pid) == process.startTimeEpochSeconds {
            guard live.contains(process), process.isSecondaryMessagesInstance else { throw POSIXError(.EBUSY) }
        }
        try terminate(live.filter(\.isSecondaryMessagesInstance))
        if state != nil { try FileManager.default.removeItem(at: paths.stateURL) }
        ownedLock.withLock {
            ownedSecondaries.removeAll()
            journalNeedsWrite = false
        }
    }

    func prepareSecondaryJournal() throws {
        try paths.record(secondaries: [], at: now(), parent: currentHostApplicationSerialNumber())
    }

    var hasRecordedSecondaries: Bool { ownedLock.withLock { !ownedSecondaries.isEmpty } }

    public func isScreenLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    public func now() -> Date { Date() }

    public func sleep(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    public func listMessagesProcesses() -> [WriteHostProcessIdentity] {
        let state = try? paths.readState()
        let identities = (state?.ownedProcesses ?? []) + ownedLock.withLock { ownedSecondaries }
        let host = state.flatMap { state -> Int32? in
            guard let start = state.hostStartTime, Self.startTime(state.hostPid) == start else { return nil }
            return state.hostPid
        }
        return processes { pid, start in
            guard state?.primaryInstance != true, self.isSuppressedSecondary(pid: pid) else { return false }
            let identity = WriteHostProcessIdentity(pid: pid, startTimeEpochSeconds: start,
                                                    isSecondaryMessagesInstance: true)
            return identities.contains(identity) ||
                self.launched(pid, by: host, parent: state?.hostApplicationSerialNumber)
        }
    }

    private func launched(_ pid: Int32, by host: Int32?, parent: String?) -> Bool {
        // LaunchServices may omit parentASN. Beeper holds a per-PID file while parking that window.
        if let host, Self.process(host, holds: "/private/tmp/beeper-imessage-messages-\(pid)-\(getuid()).lock") {
            return true
        }
        return parent != nil && serialNumber("parentASN", pid: pid) == parent
    }

    private func processes(secondary: (Int32, Double) -> Bool) -> [WriteHostProcessIdentity] {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS").compactMap { app in
            let process = app.processIdentifier
            guard let start = Self.startTime(process) else { return nil }
            return .init(pid: process, startTimeEpochSeconds: start,
                         isSecondaryMessagesInstance: secondary(process, start))
        }
    }

    var hasRunningMessages: Bool { !messagesPIDs().isEmpty }

    private func messagesPIDs() -> Set<Int32> {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MobileSMS")
        return Set(applications.map(\.processIdentifier))
    }

    /// Fixed for this process's lifetime, so look it up once instead of launching `lsappinfo` on every write.
    func currentHostApplicationSerialNumber() -> String? {
        if let cached = ownedLock.withLock({ hostSerialNumber }) { return cached }
        let found = serialNumber("ASN", pid: getpid())
        ownedLock.withLock { hostSerialNumber = found }
        return found
    }

    /// Stops recording new secondaries, then terminates every one this host owns.
    func terminateCurrentHostSecondaries() throws {
        ownedLock.withLock { disposing = true }
        try terminateSecondaries()
    }

    func terminateSecondaries(observedBeforeStop: [WriteHostProcessIdentity] = []) throws {
        let owned = listMessagesProcesses().filter(\.isSecondaryMessagesInstance)
        let targets = owned + observedBeforeStop.filter { !owned.contains($0) }
        try terminate(targets)
    }

    private func terminate(_ targets: [WriteHostProcessIdentity]) throws {
        let results = targets.map { terminateVerifiedProcess(pid: $0.pid, expectedStartTime: $0.startTimeEpochSeconds) }
        if results.contains(false) { throw POSIXError(.EBUSY) }
    }

    /// Persist ownership during a cold launch, even if the host later dies waiting for Beeper's readback.
    func trackSecondaryLaunches() -> @Sendable () -> Void {
        let before = messagesPIDs()
        let persisted = (try? paths.readState())?.ownedProcesses ?? []
        let parent = currentHostApplicationSerialNumber()
        let queue = DispatchQueue(label: "granny.messages.secondary")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let inspect: @Sendable () -> Void = {
            do {
                try self.recordNewSecondary(excluding: before, persisted: persisted, parent: parent)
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

    static func startTime(_ process: pid_t) -> Double? {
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
        for signal in [SIGTERM, SIGKILL] {
            guard Self.startTime(pid) == expectedStartTime else { return true }
            guard isSuppressedSecondary(pid: pid) else { return false }
            guard Self.startTime(pid) == expectedStartTime else { return true }
            guard kill(pid, signal) == 0 else { return errno == ESRCH }
            for _ in 0..<20 {
                if Self.startTime(pid) != expectedStartTime { return true }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        return Self.startTime(pid) != expectedStartTime
    }

    /// Secondary Messages instances launched by Beeper are Dock-suppressed (`ApplicationType` is `"UIElement"` or
    /// `"invalid"`, never `"Foreground"`) and launched via `NSWorkspace.openApplication` (where `LSParentASN` is null).
    private func recordNewSecondary(
        excluding previous: Set<Int32>, persisted: [WriteHostProcessIdentity], parent: String?
    ) throws {
        let known = persisted + ownedLock.withLock { ownedSecondaries }
        let candidates = processes { pid, start in
            !previous.contains(pid) &&
                !known.contains(where: { $0.pid == pid && $0.startTimeEpochSeconds == start }) &&
                self.isSuppressedSecondary(pid: pid)
        }.filter(\.isSecondaryMessagesInstance)
        let new = candidates.filter { self.launched($0.pid, by: getpid(), parent: parent) }
        try ownedLock.withLock {
            guard !disposing, !new.isEmpty || journalNeedsWrite else { return }
            ownedSecondaries += new.filter { !ownedSecondaries.contains($0) }
            journalNeedsWrite = true
            try paths.record(secondaries: ownedSecondaries, at: now(), parent: parent)
            journalNeedsWrite = false
        }
    }

    static func process(_ pid: pid_t, holds path: String) -> Bool {
        let size = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, nil, 0)
        guard size > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride)
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, path, 0, &pids, size)
        return bytes > 0 && pids.prefix(Int(bytes) / MemoryLayout<pid_t>.stride).contains(pid)
    }

    @MainActor
    static func restart() async throws {
        let bundle = "com.apple.MobileSMS"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw GrannyError(code: "messages_missing", message: "Could not locate Messages.app.")
        }
        let primary = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .filter { $0.activationPolicy == .regular }
        for app in primary {
            guard app.terminate() || app.isTerminated else { throw POSIXError(.EBUSY) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while primary.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else {
                throw GrannyError(code: "messages_quit_timeout", message: "Messages did not finish quitting.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let launch = NSWorkspace.OpenConfiguration()
        launch.createsNewApplicationInstance = true
        launch.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: launch)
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
