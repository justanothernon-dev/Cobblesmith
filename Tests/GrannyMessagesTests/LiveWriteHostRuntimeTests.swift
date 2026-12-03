import Darwin
import Foundation
import GrannyCore
@testable import GrannyMessages
import Testing

private final class SimulatedProcessEnvironment: @unchecked Sendable {
    private let lock = NSLock()
    private var apps: [Int32: RunningMessagesApplication]
    private var startTimes: [Int32: Double]
    private var heldPaths: [Int32: Set<String>]
    private var recordedSignals: [(pid: Int32, signal: Int32)] = []
    private let exitOnSignal: Set<Int32>
    private let deregisterOnSIGTERM: Set<Int32>
    let hostPID: Int32
    let uid: uid_t
    let nowDate: Date
    let lockDirectoryURL: URL

    init(
        apps: [RunningMessagesApplication],
        extraStartTimes: [Int32: Double] = [:],
        heldPaths: [Int32: Set<String>] = [:],
        exitOnSignal: Set<Int32> = [SIGTERM, SIGKILL],
        deregisterOnSIGTERM: Set<Int32> = [],
        hostPID: Int32 = 42_000,
        uid: uid_t = getuid(),
        now: Date = Date(timeIntervalSince1970: 1_765_000_000),
        lockDirectoryURL: URL
    ) {
        self.apps = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, $0) })
        var starts = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, $0.startTimeEpochSeconds) })
        for (pid, start) in extraStartTimes { starts[pid] = start }
        starts[hostPID] = now.timeIntervalSince1970 - 300
        self.startTimes = starts
        self.heldPaths = heldPaths
        self.exitOnSignal = exitOnSignal
        self.deregisterOnSIGTERM = deregisterOnSIGTERM
        self.hostPID = hostPID
        self.uid = uid
        self.nowDate = now
        self.lockDirectoryURL = lockDirectoryURL
    }

    var signals: [(pid: Int32, signal: Int32)] { lock.withLock { recordedSignals } }

    func addApp(_ app: RunningMessagesApplication, heldBy pid: Int32? = nil, lockPath: String? = nil) {
        lock.withLock {
            apps[app.pid] = app
            startTimes[app.pid] = app.startTimeEpochSeconds
            if let pid, let lockPath { heldPaths[pid, default: []].insert(lockPath) }
        }
    }

    func makeProbe() -> MessagesProcessProbe {
        MessagesProcessProbe(
            runningApplications: { [self] in lock.withLock { Array(apps.values) } },
            application: { [self] pid in lock.withLock { apps[pid] } },
            startTime: { [self] pid in lock.withLock { startTimes[pid] } },
            processHoldsPath: { [self] pid, path in lock.withLock { heldPaths[pid]?.contains(path) == true } },
            signalProcess: { [self] pid, signal in
                lock.withLock {
                    guard startTimes[pid] != nil else { return ESRCH }
                    recordedSignals.append((pid: pid, signal: signal))
                    if signal == SIGTERM && deregisterOnSIGTERM.contains(pid) { apps.removeValue(forKey: pid) }
                    if exitOnSignal.contains(signal) {
                        apps.removeValue(forKey: pid)
                        startTimes.removeValue(forKey: pid)
                    }
                    return 0
                }
            },
            currentPID: { [self] in hostPID },
            currentUID: { [self] in uid },
            now: { [self] in nowDate },
            lockDirectoryURL: lockDirectoryURL,
            pollSleepSeconds: 0
        )
    }
}

@Suite("LiveWriteHostRuntime Orphan Reclamation")
struct LiveWriteHostRuntimeTests {
    private let now = Date(timeIntervalSince1970: 1_765_000_000)

    private func app(_ pid: Int32, age: TimeInterval, regular: Bool = false) -> RunningMessagesApplication {
        RunningMessagesApplication(
            pid: pid, startTimeEpochSeconds: now.timeIntervalSince1970 - age, isRegularActivationPolicy: regular
        )
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-lwh-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePaths(in dir: URL) -> WriteHostPaths {
        WriteHostPaths(
            socketURL: dir.appendingPathComponent("host.sock"),
            stateURL: dir.appendingPathComponent("permission-host-messages.json")
        )
    }

    private func createLockFile(in dir: URL, pid: Int32, uid: uid_t = getuid()) throws -> URL {
        let url = dir.appendingPathComponent("beeper-imessage-messages-\(pid)-\(uid).lock", isDirectory: false)
        try Data().write(to: url)
        return url
    }

    @Test("Reclaims an orphaned hidden Messages instance when no ownership journal exists")
    func reclaimsOrphanedHiddenMessagesWithoutJournal() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 19_090
        let lockURL = try createLockFile(in: dir, pid: orphanPID)
        let env = SimulatedProcessEnvironment(apps: [app(orphanPID, age: 60)], now: now, lockDirectoryURL: dir)

        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.map(\.pid) == [orphanPID])
        #expect(env.signals.map(\.signal) == [SIGTERM])
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Leaves a normal user-launched foreground Messages.app untouched even if a stale lock file exists")
    func leavesNormalUserMessagesUntouched() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let primaryPID: Int32 = 21_001
        let lockURL = try createLockFile(in: dir, pid: primaryPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(primaryPID, age: 120, regular: true)], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.hasRunningPrimaryMessages)
        #expect(runtime.detectOrphanedSecondaryPIDs().isEmpty)
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Leaves a hidden Messages instance untouched when another live owner holds its kernel flock")
    func leavesActivelyFlockedSecondaryUntouched() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ownedPID: Int32 = 22_002
        let lockURL = try createLockFile(in: dir, pid: ownedPID)

        let ownerFD = open(lockURL.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        try #require(ownerFD >= 0)
        defer { close(ownerFD) }
        try #require(flock(ownerFD, LOCK_EX | LOCK_NB) == 0)

        let env = SimulatedProcessEnvironment(apps: [app(ownedPID, age: 120)], now: now, lockDirectoryURL: dir)
        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.detectOrphanedSecondaryPIDs().isEmpty)
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Skips young hidden instances, instances without a lock file, and symlinked lock files")
    func skipsYoungUnpairedAndSymlinkLockCandidates() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let youngPID: Int32 = 23_001
        let noLockPID: Int32 = 23_002
        let symlinkPID: Int32 = 23_003
        _ = try createLockFile(in: dir, pid: youngPID)

        let targetURL = dir.appendingPathComponent("real-target.lock")
        try Data().write(to: targetURL)
        let symlinkURL = dir.appendingPathComponent("beeper-imessage-messages-\(symlinkPID)-\(getuid()).lock")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

        let env = SimulatedProcessEnvironment(
            apps: [app(youngPID, age: 2), app(noLockPID, age: 90), app(symlinkPID, age: 90)],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.detectOrphanedSecondaryPIDs().isEmpty)
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: targetURL.path))
    }

    @Test("Refuses journal cleanup when another recorded host process is still running")
    func refusesCleanupWhenOwningHostIsStillAlive() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = makePaths(in: dir)
        let otherHostPID: Int32 = 55_001
        let otherHostStart = now.timeIntervalSince1970 - 200
        let secondaryPID: Int32 = 24_001
        _ = try createLockFile(in: dir, pid: secondaryPID)

        let recorded = WriteHostProcessIdentity(
            pid: secondaryPID, startTimeEpochSeconds: now.timeIntervalSince1970 - 60, isSecondaryMessagesInstance: true
        )
        try paths.record(secondaries: [recorded], at: now, hostPid: otherHostPID, hostStartTime: otherHostStart)

        let env = SimulatedProcessEnvironment(
            apps: [app(secondaryPID, age: 60)], extraStartTimes: [otherHostPID: otherHostStart],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveWriteHostRuntime(paths: paths, probe: env.makeProbe())
        let error = #expect(throws: POSIXError.self) { try runtime.cleanOwnershipJournal() }
        #expect(error?.code == .EBUSY)
        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Records a newly spawned suppressed secondary via native activationPolicy and cleans it on shutdown")
    func recordsOwnedSecondaryAndReclaimsOnCleanShutdown() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = makePaths(in: dir)
        let (primaryPID, secondaryPID): (Int32, Int32) = (25_001, 25_002)
        let lockURL = try createLockFile(in: dir, pid: secondaryPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(primaryPID, age: 600, regular: true)], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveWriteHostRuntime(paths: paths, probe: env.makeProbe())
        try runtime.prepareSecondaryJournal()
        #expect(!runtime.hasRecordedSecondaries)

        env.addApp(app(secondaryPID, age: 1), heldBy: env.hostPID, lockPath: lockURL.path)
        try runtime.recordNewSecondary(excluding: [primaryPID], persisted: [])

        #expect(runtime.hasRecordedSecondaries)
        let saved = try #require(try paths.readState())
        #expect(saved.ownedProcesses.map(\.pid) == [secondaryPID])

        try runtime.cleanOwnershipJournal()

        #expect(env.signals.map(\.pid) == [secondaryPID])
        #expect(env.signals.map(\.signal) == [SIGTERM])
        #expect(!runtime.hasRecordedSecondaries)
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Escalates to SIGKILL when a hung secondary ignores SIGTERM after LaunchServices deregistration")
    func escalatesToSIGKILLWhenSecondaryHangsAfterDeregistering() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 26_001
        let lockURL = try createLockFile(in: dir, pid: orphanPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(orphanPID, age: 60)], exitOnSignal: [SIGKILL],
            deregisterOnSIGTERM: [orphanPID], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        try runtime.reclaimOrphanedSecondaries()

        #expect(env.signals.map(\.pid) == [orphanPID, orphanPID])
        #expect(env.signals.map(\.signal) == [SIGTERM, SIGKILL])
        #expect(!FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Passive orphan detection reports unleased hidden PIDs without signaling or removing lock files")
    func passiveOrphanDetectionReportsWithoutMutating() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 27_001
        let primaryPID: Int32 = 27_002
        let activePID: Int32 = 27_003
        let orphanLock = try createLockFile(in: dir, pid: orphanPID)
        _ = try createLockFile(in: dir, pid: primaryPID)
        let activeLock = try createLockFile(in: dir, pid: activePID)
        let ownerFD = open(activeLock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        try #require(ownerFD >= 0)
        defer { close(ownerFD) }
        try #require(flock(ownerFD, LOCK_EX | LOCK_NB) == 0)

        let env = SimulatedProcessEnvironment(
            apps: [app(orphanPID, age: 45), app(primaryPID, age: 45, regular: true), app(activePID, age: 45)],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveWriteHostRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.detectOrphanedSecondaryPIDs() == [orphanPID])
        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: orphanLock.path))
    }

    @Test("Direct write finalization surfaces cleanup failures with leftover PIDs and skips dry-run")
    func directWriteFinalizationSurfacesCleanupErrors() async {
        final class FailingSecondaryController: MessagesSecondaryController, @unchecked Sendable {
            private let lock = NSLock()
            private var disposeAttempts = 0
            var disposeCount: Int { lock.withLock { disposeAttempts } }
            var isActive: Bool { true }
            var useSecondaryInstance: Bool { true }
            func ensureReady(primaryInstance: Bool) async throws {}
            func disposeSecondary() async throws {
                lock.withLock { disposeAttempts += 1 }
                throw POSIXError(.EBUSY)
            }
        }
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var value: Int { lock.withLock { count } }
            func increment() { lock.withLock { count += 1 } }
        }

        let controller = FailingSecondaryController()
        let coordinator = MessagesHostCoordinator(
            readEngine: FixtureMessagesReadEngine(),
            writeEngine: FixtureMessagesWriteEngine(),
            watchBroadcaster: MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine()),
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)),
            runtime: FixtureWriteHostRuntime(),
            secondaryController: controller
        )
        let engineShutdowns = Counter()

        let dryWarning = await coordinator.finalizeDirectWrite(
            dryRun: true,
            remainingSecondaryPIDs: { [19_090] },
            shutdownEngine: { engineShutdowns.increment() }
        )
        #expect(dryWarning == nil && controller.disposeCount == 0 && engineShutdowns.value == 0)

        let warning = await coordinator.finalizeDirectWrite(
            dryRun: false,
            remainingSecondaryPIDs: { [19_090] },
            shutdownEngine: { engineShutdowns.increment() }
        )
        #expect(controller.disposeCount == 1 && engineShutdowns.value == 1)
        #expect(warning?.contains("19090") == true)
        #expect(warning?.contains("granny stop-host") == true)
    }
}
