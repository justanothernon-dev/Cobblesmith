import AppKit
import CoreGraphics
import Darwin
import Foundation
import SmithCore

extension SecondaryMessagesPaths {
    func record(
        secondaries: [SecondaryMessagesProcessIdentity],
        at date: Date,
        primaryInstance: Bool = false,
        hostPid: Int32 = getpid(),
        hostStartTime: Double? = LiveSecondaryMessagesRuntime.startTime(getpid())
    ) throws {
        let record = SecondaryMessagesStateRecord(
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

public final class LiveSecondaryMessagesRuntime: SecondaryMessagesRuntime, @unchecked Sendable {
    /// Protects a newly launched secondary Messages instance during Beeper's brief launch-to-lease window.
    static let minimumOrphanAgeSeconds: TimeInterval = 5

    private let paths: SecondaryMessagesPaths
    private let probe: MessagesProcessProbe
    private let ownedLock = NSLock()
    private var disposing = false
    private var journalNeedsWrite = false
    private var ownedSecondaries: [SecondaryMessagesProcessIdentity] = []

    public init(paths: SecondaryMessagesPaths = .default()) {
        self.paths = paths
        self.probe = .live
    }

    init(paths: SecondaryMessagesPaths, probe: MessagesProcessProbe) {
        self.paths = paths
        self.probe = probe
    }

    public func cleanOwnershipJournal() throws {
        let state = try paths.readState()
        let journalFromOtherHost = state.map { $0.hostPid != probe.currentPID() } ?? false
        if let state, journalFromOtherHost, let hostStart = state.hostStartTime,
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
            if journalFromOtherHost {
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
        probe.runningApplications().filter { app in
            isOrphanCandidate(app)
                && probe.hasPassiveUnleasedOrphanLock(
                    forMessagesPID: app.pid,
                    processStartTime: app.startTimeEpochSeconds
                )
        }.map(\.pid).sorted()
    }

    /// Terminates Dock-suppressed `Messages.app` instances proven unowned via kernel `flock` on their Beeper lock file.
    func reclaimOrphanedSecondaries() throws {
        let firstError = probe.runningApplications()
            .filter(isOrphanCandidate)
            .compactMap {
                terminateUnlessLeased(
                    pid: $0.pid,
                    startTime: $0.startTimeEpochSeconds,
                    minimumModTime: $0.startTimeEpochSeconds,
                    evenWithoutLock: false
                )
            }
            .first
        if let firstError { throw firstError }
    }

    /// Returns any secondary Messages PIDs still owned or unleased after a cleanup failure.
    public func remainingSecondaryPIDs() -> [Int32] {
        let owned = listMessagesProcesses().filter(\.isSecondaryMessagesInstance).map(\.pid)
        return Set(owned + detectOrphanedSecondaryPIDs()).sorted()
    }

    func prepareSecondaryJournal() throws {
        try writeJournal(secondaries: [])
    }

    var hasRecordedSecondaries: Bool { ownedLock.withLock { !ownedSecondaries.isEmpty } }

    public func isScreenLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    public func now() -> Date { probe.now() }

    public func sleep(milliseconds: Int) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    public func listMessagesProcesses() -> [SecondaryMessagesProcessIdentity] {
        let state = try? paths.readState()
        let identities = (state?.ownedProcesses ?? []) + ownedLock.withLock { ownedSecondaries }
        let host = state.flatMap { state -> Int32? in
            guard let start = state.hostStartTime, probe.startTime(state.hostPid) == start else { return nil }
            return state.hostPid
        }
        return probe.runningApplications().map { app in
            let isSecondary = state?.primaryInstance != true
                && !app.isRegularActivationPolicy
                && (identities.contains(app.identity(secondary: true)) || launched(app.pid, by: host))
            return app.identity(secondary: isSecondary)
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

    public func cleanSecondaries(
        in state: SecondaryMessagesStateRecord, observedBeforeStop: [SecondaryMessagesProcessIdentity]
    ) throws {
        try terminateSecondaries(observedBeforeStop: observedBeforeStop)
    }

    func terminateSecondaries(observedBeforeStop: [SecondaryMessagesProcessIdentity] = []) throws {
        let owned = listMessagesProcesses().filter(\.isSecondaryMessagesInstance)
        let targets = owned + observedBeforeStop.filter { !owned.contains($0) }
        try terminate(targets)
    }

    private func terminate(_ targets: [SecondaryMessagesProcessIdentity]) throws {
        let results = targets.map { terminateVerifiedProcess(pid: $0.pid, expectedStartTime: $0.startTimeEpochSeconds) }
        if results.contains(false) { throw POSIXError(.EBUSY) }
    }

    /// Reclaims journaled secondaries from a dead previous host only if no live owner currently holds their flock.
    private func terminateRecoveredDeadHostSecondaries(_ targets: [SecondaryMessagesProcessIdentity]) throws {
        let firstError = targets.compactMap {
            terminateUnlessLeased(
                pid: $0.pid,
                startTime: $0.startTimeEpochSeconds,
                minimumModTime: nil,
                evenWithoutLock: true
            )
        }.first
        if let firstError { throw firstError }
    }

    private func terminateUnlessLeased(
        pid: Int32, startTime: Double, minimumModTime: Double?, evenWithoutLock: Bool
    ) -> POSIXError? {
        switch probe.acquireUnleasedOrphanLock(forMessagesPID: pid, minimumModTime: minimumModTime) {
        case let .acquired(descriptor):
            defer { close(descriptor) }
            return terminateVerifiedProcess(pid: pid, expectedStartTime: startTime) ? nil : POSIXError(.EBUSY)
        case .busy:
            // Another live owner (such as Beeper Desktop or an active --direct write) now holds the lease.
            return nil
        case .absent:
            guard evenWithoutLock else { return nil }
            return terminateVerifiedProcess(pid: pid, expectedStartTime: startTime) ? nil : POSIXError(.EBUSY)
        case let .failed(error):
            return error
        }
    }

    /// Persist ownership during a cold launch, even if the host later dies waiting for Beeper's readback.
    func trackSecondaryLaunches() -> @Sendable () -> Void {
        let before = messagesPIDs()
        let persisted = (try? paths.readState())?.ownedProcesses ?? []
        let queue = DispatchQueue(label: "cobble.messages.secondary")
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
        for signal in [SIGTERM, SIGKILL] {
            guard probe.startTime(pid) == expectedStartTime else { return true }
            let isRegular = probe.application(pid)?.isRegularActivationPolicy
            // Allow SIGKILL if LaunchServices already deregistered the exiting secondary, never if `.regular`.
            guard isRegular == false || (isRegular == nil && signal == SIGKILL) else { return false }
            guard probe.startTime(pid) == expectedStartTime else { return true }
            let failure = probe.signalProcess(pid, signal)
            guard failure == 0 else { return failure == ESRCH }
            for _ in 0..<20 {
                if probe.startTime(pid) != expectedStartTime { return true }
                Thread.sleep(forTimeInterval: probe.pollSleepSeconds)
            }
        }
        return probe.startTime(pid) != expectedStartTime
    }

    /// Secondary Messages instances launched by Beeper run with a non-`.regular` activation policy
    /// (such as `.accessory`, `.prohibited`, or LaunchServices' unattached `-1`) and an exclusive Beeper lock file.
    func recordNewSecondary(excluding previous: Set<Int32>, persisted: [SecondaryMessagesProcessIdentity]) throws {
        let hostPID = probe.currentPID()
        let known = persisted + ownedLock.withLock { ownedSecondaries }
        let new = probe.runningApplications().compactMap { app -> SecondaryMessagesProcessIdentity? in
            let alreadyKnown = known.contains {
                $0.pid == app.pid && $0.startTimeEpochSeconds == app.startTimeEpochSeconds
            }
            guard !previous.contains(app.pid),
                  !app.isRegularActivationPolicy,
                  !alreadyKnown,
                  launched(app.pid, by: hostPID) else {
                return nil
            }
            return app.identity(secondary: true)
        }
        try ownedLock.withLock {
            guard !disposing, !new.isEmpty || journalNeedsWrite else { return }
            ownedSecondaries += new.filter { !ownedSecondaries.contains($0) }
            journalNeedsWrite = true
            try writeJournal(secondaries: ownedSecondaries)
            journalNeedsWrite = false
        }
    }

    private func writeJournal(secondaries: [SecondaryMessagesProcessIdentity]) throws {
        let hostPID = probe.currentPID()
        try paths.record(secondaries: secondaries, at: now(), hostPid: hostPID, hostStartTime: probe.startTime(hostPID))
    }

    private func isOrphanCandidate(_ app: RunningMessagesApplication) -> Bool {
        !app.isRegularActivationPolicy
            && probe.now().timeIntervalSince1970 - app.startTimeEpochSeconds > Self.minimumOrphanAgeSeconds
    }
}

public extension LiveSecondaryMessagesRuntime {
    @MainActor
    static func restart() async throws {
        let bundle = RunningMessagesApplication.bundleIdentifier
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw SmithError(code: "messages_missing", message: "Could not locate Messages.app.")
        }
        let primary = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .filter { $0.activationPolicy == .regular }
        for app in primary {
            guard app.terminate() || app.isTerminated else { throw POSIXError(.EBUSY) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while primary.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else {
                throw SmithError(code: "messages_quit_timeout", message: "Messages did not finish quitting.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let launch = NSWorkspace.OpenConfiguration()
        launch.createsNewApplicationInstance = true
        launch.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: launch)
    }
}
