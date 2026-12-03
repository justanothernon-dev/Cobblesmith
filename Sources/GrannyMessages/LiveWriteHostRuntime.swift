import AppKit
import CoreGraphics
import Darwin
import Foundation
import GrannyCore

extension WriteHostPaths {
    func record(
        secondaries: [WriteHostProcessIdentity],
        at date: Date,
        primaryInstance: Bool = false,
        hostPid: Int32 = getpid(),
        hostStartTime: Double? = LiveWriteHostRuntime.startTime(getpid())
    ) throws {
        let record = WriteHostStateRecord(
            hostPid: hostPid,
            secondaryMessages: nil,
            updatedAt: ISO8601DateFormatter().string(from: date),
            hostApplicationSerialNumber: nil,
            primaryInstance: primaryInstance,
            secondaryProcesses: secondaries,
            hostStartTime: hostStartTime
        )
        try FileManager.default.createDirectory(
            at: stateURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try JSONEncoder().encode(record).write(to: stateURL, options: .atomic)
    }
}

public final class LiveWriteHostRuntime: WriteHostRuntime, @unchecked Sendable {
    static let minimumOrphanAgeSeconds: TimeInterval = 5

    private let paths: WriteHostPaths
    private let probe: MessagesProcessProbe
    private let ownedLock = NSLock()
    private var disposing = false
    private var journalNeedsWrite = false
    private var ownedSecondaries: [WriteHostProcessIdentity] = []

    public init(paths: WriteHostPaths = .default()) {
        self.paths = paths
        self.probe = .live
    }

    init(paths: WriteHostPaths, probe: MessagesProcessProbe) {
        self.paths = paths
        self.probe = probe
    }

    public func cleanOwnershipJournal() throws {
        let state = try paths.readState()
        let isDeadOtherHostJournal = state != nil && state?.hostPid != probe.currentPID()
        if let state, isDeadOtherHostJournal, let hostStart = state.hostStartTime,
           probe.startTime(state.hostPid) == hostStart {
            // Never terminate a secondary Messages instance owned by another still-live host process.
            throw POSIXError(.EBUSY)
        }
        let recorded = (state?.ownedProcesses ?? []) + ownedLock.withLock { ownedSecondaries }
        if state != nil || !recorded.isEmpty {
            // If a recorded process is still alive but its identity cannot be verified, keep the journal for retry.
            let live = listMessagesProcesses()
            for process in recorded where probe.startTime(process.pid) == process.startTimeEpochSeconds {
                guard live.contains(process), process.isSecondaryMessagesInstance else { throw POSIXError(.EBUSY) }
            }
            let targets = live.filter(\.isSecondaryMessagesInstance)
            if isDeadOtherHostJournal {
                try terminateRecoveredDeadHostSecondaries(targets)
            } else {
                try terminate(targets)
            }
            if state != nil { try FileManager.default.removeItem(at: paths.stateURL) }
            ownedLock.withLock {
                ownedSecondaries.removeAll()
                journalNeedsWrite = false
            }
        }
        try reclaimOrphanedSecondaries()
    }

    /// Passively detects Dock-suppressed `Messages.app` instances whose Beeper lease lock has no live owner.
    public func detectOrphanedSecondaryPIDs() -> [Int32] {
        probe.runningApplications().compactMap { app in
            guard isOrphanCandidate(app),
                  probe.hasPassiveUnleasedOrphanLock(
                      forMessagesPID: app.pid,
                      processStartTime: app.startTimeEpochSeconds
                  ) else {
                return nil
            }
            return app.pid
        }.sorted()
    }

    /// Terminates Dock-suppressed `Messages.app` instances proven unowned via kernel `flock` on their Beeper lock file.
    public func reclaimOrphanedSecondaries() throws {
        var firstError: POSIXError?
        for app in probe.runningApplications() where isOrphanCandidate(app) {
            switch probe.acquireUnleasedOrphanLock(
                forMessagesPID: app.pid,
                minimumModTime: app.startTimeEpochSeconds
            ) {
            case let .acquired(descriptor):
                defer { close(descriptor) }
                guard probe.startTime(app.pid) == app.startTimeEpochSeconds else { continue }
                if !terminateVerifiedProcess(pid: app.pid, expectedStartTime: app.startTimeEpochSeconds) {
                    firstError = firstError ?? POSIXError(.EBUSY)
                }
            case .absent, .busy:
                continue
            case let .failed(error):
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Returns any secondary Messages PIDs still owned or unleased after a cleanup failure.
    public func remainingSecondaryPIDs() -> [Int32] {
        let owned = listMessagesProcesses().filter(\.isSecondaryMessagesInstance).map(\.pid)
        return Array(Set(owned + detectOrphanedSecondaryPIDs())).sorted()
    }

    func prepareSecondaryJournal() throws {
        let hostPID = probe.currentPID()
        try paths.record(secondaries: [], at: now(), hostPid: hostPID, hostStartTime: probe.startTime(hostPID))
    }

    var hasRecordedSecondaries: Bool { ownedLock.withLock { !ownedSecondaries.isEmpty } }

    public func isScreenLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    public func now() -> Date { probe.now() }

    public func sleep(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    public func listMessagesProcesses() -> [WriteHostProcessIdentity] {
        let state = try? paths.readState()
        let identities = (state?.ownedProcesses ?? []) + ownedLock.withLock { ownedSecondaries }
        let host = state.flatMap { state -> Int32? in
            guard let start = state.hostStartTime, probe.startTime(state.hostPid) == start else { return nil }
            return state.hostPid
        }
        return probe.runningApplications().map { app in
            let isSecondary: Bool
            if state?.primaryInstance != true && !app.isRegularActivationPolicy {
                let identity = WriteHostProcessIdentity(
                    pid: app.pid,
                    startTimeEpochSeconds: app.startTimeEpochSeconds,
                    isSecondaryMessagesInstance: true
                )
                isSecondary = identities.contains(identity) || launched(app.pid, by: host)
            } else {
                isSecondary = false
            }
            return WriteHostProcessIdentity(
                pid: app.pid,
                startTimeEpochSeconds: app.startTimeEpochSeconds,
                isSecondaryMessagesInstance: isSecondary
            )
        }
    }

    private func launched(_ pid: Int32, by host: Int32?) -> Bool {
        // Beeper holds an exclusive per-PID lock file while coordinating that secondary window.
        guard let host else { return false }
        return probe.processHoldsPath(host, probe.lockFilePath(forMessagesPID: pid))
    }

    var hasRunningPrimaryMessages: Bool {
        probe.runningApplications().contains(where: \.isRegularActivationPolicy)
    }

    private func messagesPIDs() -> Set<Int32> {
        Set(probe.runningApplications().map(\.pid))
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

    /// Reclaims journaled secondaries from a dead previous host only if no live owner currently holds their flock.
    private func terminateRecoveredDeadHostSecondaries(_ targets: [WriteHostProcessIdentity]) throws {
        var firstError: POSIXError?
        for target in targets {
            switch probe.acquireUnleasedOrphanLock(forMessagesPID: target.pid, minimumModTime: nil) {
            case let .acquired(descriptor):
                defer { close(descriptor) }
                if !terminateVerifiedProcess(pid: target.pid, expectedStartTime: target.startTimeEpochSeconds) {
                    firstError = firstError ?? POSIXError(.EBUSY)
                }
            case .busy:
                // Another live owner (such as Beeper Desktop or an active --direct write) now holds the lease.
                continue
            case .absent:
                if !terminateVerifiedProcess(pid: target.pid, expectedStartTime: target.startTimeEpochSeconds) {
                    firstError = firstError ?? POSIXError(.EBUSY)
                }
            case let .failed(error):
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Persist ownership during a cold launch, even if the host later dies waiting for Beeper's readback.
    func trackSecondaryLaunches() -> @Sendable () -> Void {
        let before = messagesPIDs()
        let persisted = (try? paths.readState())?.ownedProcesses ?? []
        let queue = DispatchQueue(label: "granny.messages.secondary")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let inspect: @Sendable () -> Void = {
            do {
                try self.recordNewSecondary(excluding: before, persisted: persisted)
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
        ProcessInspection.startTimeMicroseconds(process).map { Double($0) / 1_000_000 }
    }

    public func terminateProcess(pid: Int32) -> Bool {
        guard let owned = listMessagesProcesses().first(where: { $0.pid == pid && $0.isSecondaryMessagesInstance })
        else { return false }
        return terminateVerifiedProcess(pid: pid, expectedStartTime: owned.startTimeEpochSeconds)
    }

    private func terminateVerifiedProcess(pid: Int32, expectedStartTime: Double) -> Bool {
        for (index, signal) in [SIGTERM, SIGKILL].enumerated() {
            guard probe.startTime(pid) == expectedStartTime else { return true }
            if index == 0 {
                guard isSuppressedSecondary(pid: pid) else { return false }
            } else {
                // Allow SIGKILL if LaunchServices already deregistered the exiting secondary, never if `.regular`.
                guard probe.application(pid)?.isRegularActivationPolicy != true else { return false }
            }
            guard probe.startTime(pid) == expectedStartTime else { return true }
            let failure = probe.signalProcess(pid, signal)
            guard failure == 0 else { return failure == ESRCH }
            for _ in 0..<20 {
                if probe.startTime(pid) != expectedStartTime { return true }
                if probe.pollSleepSeconds > 0 { Thread.sleep(forTimeInterval: probe.pollSleepSeconds) }
            }
        }
        return probe.startTime(pid) != expectedStartTime
    }

    /// Secondary Messages instances launched by Beeper run with a non-`.regular` activation policy
    /// (such as `.accessory`, `.prohibited`, or LaunchServices' unattached `-1`) and an exclusive Beeper lock file.
    func recordNewSecondary(excluding previous: Set<Int32>, persisted: [WriteHostProcessIdentity]) throws {
        let hostPID = probe.currentPID()
        let known = persisted + ownedLock.withLock { ownedSecondaries }
        let new = probe.runningApplications().compactMap { app -> WriteHostProcessIdentity? in
            let alreadyKnown = known.contains {
                $0.pid == app.pid && $0.startTimeEpochSeconds == app.startTimeEpochSeconds
            }
            guard !previous.contains(app.pid),
                  !app.isRegularActivationPolicy,
                  !alreadyKnown,
                  launched(app.pid, by: hostPID) else {
                return nil
            }
            return WriteHostProcessIdentity(
                pid: app.pid,
                startTimeEpochSeconds: app.startTimeEpochSeconds,
                isSecondaryMessagesInstance: true
            )
        }
        try ownedLock.withLock {
            guard !disposing, !new.isEmpty || journalNeedsWrite else { return }
            ownedSecondaries += new.filter { !ownedSecondaries.contains($0) }
            journalNeedsWrite = true
            try paths.record(
                secondaries: ownedSecondaries, at: now(),
                hostPid: hostPID, hostStartTime: probe.startTime(hostPID)
            )
            journalNeedsWrite = false
        }
    }

    private func isSuppressedSecondary(pid: Int32) -> Bool {
        guard let app = probe.application(pid) else { return false }
        return !app.isRegularActivationPolicy
    }

    private func isOrphanCandidate(_ app: RunningMessagesApplication) -> Bool {
        guard !app.isRegularActivationPolicy else { return false }
        guard probe.now().timeIntervalSince1970 - app.startTimeEpochSeconds > Self.minimumOrphanAgeSeconds else {
            return false
        }
        let lockPath = probe.lockFilePath(forMessagesPID: app.pid)
        return !probe.processHoldsPath(probe.currentPID(), lockPath)
    }
}

public extension LiveWriteHostRuntime {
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
}
