import SmithTestSupport
import Darwin
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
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
        now: Date = Date(),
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
            anyProcessHoldsPath: { path in ProcessInspection.anyProcessHoldsPath(path) },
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

@Suite("LiveSecondaryMessagesRuntime Orphan Reclamation")
struct LiveSecondaryMessagesRuntimeTests {
    private let now = Date()

    private func app(_ pid: Int32, age: TimeInterval, regular: Bool = false) -> RunningMessagesApplication {
        RunningMessagesApplication(
            pid: pid, startTimeEpochSeconds: now.timeIntervalSince1970 - age, isRegularActivationPolicy: regular
        )
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-lwh-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePaths(in dir: URL) -> SecondaryMessagesPaths {
        SecondaryMessagesPaths(
            socketURL: dir.appendingPathComponent("host.sock"),
            stateURL: dir.appendingPathComponent("permission-host-messages.json")
        )
    }

    private func createLockFile(
        in dir: URL, pid: Int32, uid: uid_t = getuid(), modifiedAt: Date? = nil
    ) throws -> URL {
        let url = dir.appendingPathComponent("beeper-imessage-messages-\(pid)-\(uid).lock", isDirectory: false)
        try Data().write(to: url)
        if let modifiedAt {
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
        return url
    }

    private func holdLock(at url: URL) throws -> Int32 {
        let descriptor = open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    @Test("Reclaims an orphaned hidden Messages instance without a journal while preserving lock inode")
    func reclaimsOrphanedHiddenMessagesWithoutJournal() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 41_001
        let lockURL = try createLockFile(in: dir, pid: orphanPID)
        let env = SimulatedProcessEnvironment(apps: [app(orphanPID, age: 60)], now: now, lockDirectoryURL: dir)

        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.map(\.pid) == [orphanPID])
        #expect(env.signals.map(\.signal) == [SIGTERM])
        #expect(FileManager.default.fileExists(atPath: lockURL.path))
    }

    @Test("Leaves a normal user-launched foreground Messages.app untouched even if a stale lock file exists")
    func leavesNormalUserMessagesUntouched() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let primaryPID: Int32 = 41_002
        let lockURL = try createLockFile(in: dir, pid: primaryPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(primaryPID, age: 120, regular: true)], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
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
        let ownedPID: Int32 = 41_003
        let lockURL = try createLockFile(in: dir, pid: ownedPID)

        let ownerFD = try holdLock(at: lockURL)
        defer { close(ownerFD) }

        let env = SimulatedProcessEnvironment(apps: [app(ownedPID, age: 120)], now: now, lockDirectoryURL: dir)
        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.detectOrphanedSecondaryPIDs().isEmpty)
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.isEmpty)
    }

    @Test("Dead-host journal recovery skips a recorded secondary now leased by another live owner")
    func deadHostJournalRecoveryRespectsActiveFlock() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = makePaths(in: dir)
        let deadHostPID: Int32 = 55_002
        let adoptedPID: Int32 = 41_004
        let lockURL = try createLockFile(in: dir, pid: adoptedPID)
        let ownerFD = try holdLock(at: lockURL)
        defer { close(ownerFD) }

        let recorded = SecondaryMessagesProcessIdentity(
            pid: adoptedPID, startTimeEpochSeconds: now.timeIntervalSince1970 - 60, isSecondaryMessagesInstance: true
        )
        try paths.record(
            secondaries: [recorded], at: now, hostPid: deadHostPID, hostStartTime: now.timeIntervalSince1970 - 200
        )

        let env = SimulatedProcessEnvironment(apps: [app(adoptedPID, age: 60)], now: now, lockDirectoryURL: dir)
        let runtime = LiveSecondaryMessagesRuntime(paths: paths, probe: env.makeProbe())
        try runtime.cleanOwnershipJournal()

        #expect(env.signals.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Skips young instances, stale lock files older than process start, missing locks, and symlinks")
    func skipsYoungStaleUnpairedAndSymlinkLockCandidates() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let youngPID: Int32 = 41_005
        let staleLockPID: Int32 = 41_006
        let noLockPID: Int32 = 41_007
        let symlinkPID: Int32 = 41_008
        _ = try createLockFile(in: dir, pid: youngPID)
        _ = try createLockFile(in: dir, pid: staleLockPID, modifiedAt: now.addingTimeInterval(-3600))

        let targetURL = dir.appendingPathComponent("real-target.lock")
        try Data().write(to: targetURL)
        let symlinkURL = dir.appendingPathComponent("beeper-imessage-messages-\(symlinkPID)-\(getuid()).lock")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetURL)

        let env = SimulatedProcessEnvironment(
            apps: [
                app(youngPID, age: 2), app(staleLockPID, age: 60),
                app(noLockPID, age: 90), app(symlinkPID, age: 90)
            ],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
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
        let secondaryPID: Int32 = 41_009
        _ = try createLockFile(in: dir, pid: secondaryPID)

        let recorded = SecondaryMessagesProcessIdentity(
            pid: secondaryPID, startTimeEpochSeconds: now.timeIntervalSince1970 - 60, isSecondaryMessagesInstance: true
        )
        try paths.record(secondaries: [recorded], at: now, hostPid: otherHostPID, hostStartTime: otherHostStart)

        let env = SimulatedProcessEnvironment(
            apps: [app(secondaryPID, age: 60)], extraStartTimes: [otherHostPID: otherHostStart],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveSecondaryMessagesRuntime(paths: paths, probe: env.makeProbe())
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
        let primaryPID: Int32 = 41_010
        let secondaryPID: Int32 = 41_011
        let orphanPID: Int32 = 41_012
        let ownedLock = try createLockFile(in: dir, pid: secondaryPID)
        let ownedLockFD = try holdLock(at: ownedLock)
        defer { close(ownedLockFD) }
        _ = try createLockFile(in: dir, pid: orphanPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(primaryPID, age: 600, regular: true)], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveSecondaryMessagesRuntime(paths: paths, probe: env.makeProbe())
        try runtime.prepareSecondaryJournal()
        #expect(!runtime.hasRecordedSecondaries)

        env.addApp(app(secondaryPID, age: 60), heldBy: env.hostPID, lockPath: ownedLock.path)
        try runtime.recordNewSecondary(excluding: [primaryPID], persisted: [])
        #expect(runtime.hasRecordedSecondaries)

        // Warm write sweep reclaims a separate orphan while preserving this host's flock-leased secondary.
        env.addApp(app(orphanPID, age: 60))
        try runtime.reclaimOrphanedSecondaries()
        #expect(env.signals.map(\.pid) == [orphanPID])

        try runtime.cleanOwnershipJournal()
        #expect(env.signals.map(\.pid) == [orphanPID, secondaryPID])
        #expect(!runtime.hasRecordedSecondaries)
        #expect(!FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    @Test("Escalates to SIGKILL when a hung secondary ignores SIGTERM after LaunchServices deregistration")
    func escalatesToSIGKILLWhenSecondaryHangsAfterDeregistering() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 41_013
        _ = try createLockFile(in: dir, pid: orphanPID)
        let env = SimulatedProcessEnvironment(
            apps: [app(orphanPID, age: 60)], exitOnSignal: [SIGKILL],
            deregisterOnSIGTERM: [orphanPID], now: now, lockDirectoryURL: dir
        )

        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        try runtime.reclaimOrphanedSecondaries()

        #expect(env.signals.map(\.pid) == [orphanPID, orphanPID])
        #expect(env.signals.map(\.signal) == [SIGTERM, SIGKILL])
    }

    @Test("Passive orphan detection reports unleased hidden PIDs without taking flock or mutating")
    func passiveOrphanDetectionReportsWithoutMutating() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let orphanPID: Int32 = 41_014
        let primaryPID: Int32 = 41_015
        let activePID: Int32 = 41_016
        let orphanLock = try createLockFile(in: dir, pid: orphanPID)
        _ = try createLockFile(in: dir, pid: primaryPID)
        let activeLock = try createLockFile(in: dir, pid: activePID)
        let ownerFD = open(activeLock.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
        try #require(ownerFD >= 0)
        defer { close(ownerFD) }

        let env = SimulatedProcessEnvironment(
            apps: [app(orphanPID, age: 45), app(primaryPID, age: 45, regular: true), app(activePID, age: 45)],
            now: now, lockDirectoryURL: dir
        )
        let runtime = LiveSecondaryMessagesRuntime(paths: makePaths(in: dir), probe: env.makeProbe())
        #expect(runtime.detectOrphanedSecondaryPIDs() == [orphanPID])
        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: orphanLock.path))
    }
}

extension LiveSecondaryMessagesRuntimeTests {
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
            runtime: FixtureSecondaryMessagesRuntime(),
            secondaryController: controller
        )
        let engineShutdowns = Counter()

        let dryWarning = await coordinator.finalizeDirectWrite(
            dryRun: true, remainingSecondaryPIDs: { [41_017] }, shutdownEngine: { engineShutdowns.increment() }
        )
        #expect(dryWarning == nil && controller.disposeCount == 0 && engineShutdowns.value == 0)

        let warningWithPID = await coordinator.finalizeDirectWrite(
            dryRun: false, remainingSecondaryPIDs: { [41_017] }, shutdownEngine: { engineShutdowns.increment() }
        )
        #expect(controller.disposeCount == 1 && engineShutdowns.value == 1)
        #expect(warningWithPID?.contains("41017") == true && warningWithPID?.contains("cobble stop-host") == true)

        let genericWarning = await coordinator.finalizeDirectWrite(
            dryRun: false, remainingSecondaryPIDs: { [] }, shutdownEngine: { engineShutdowns.increment() }
        )
        #expect(controller.disposeCount == 2 && engineShutdowns.value == 2)
        #expect(genericWarning?.contains("cobble stop-host") == true)
    }
}
