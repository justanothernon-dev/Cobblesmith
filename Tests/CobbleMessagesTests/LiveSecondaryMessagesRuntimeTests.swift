import SmithTestSupport
import Darwin
import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleMessages
import Testing

/// An in-memory process table behind `MessagesSecondaryProbe`. Lock files and `flock` leases are real files
/// in a temporary directory; `holders` reports which simulated PID has each lock path open.
final class SimulatedMessagesProcesses: @unchecked Sendable {
    let root: URL
    let hostPID: Int32 = 42_000
    let now = Date()
    private let lock = NSLock()
    private var processes: [Int32: MessagesProcessFacts] = [:]
    private var openPaths: [String: Set<Int32>] = [:]
    private var leaseDescriptors: [Int32: Int32] = [:]
    private var recorded: [(pid: Int32, signal: Int32)] = []
    private var ignored: Set<Int32> = []
    private var signalHook: (@Sendable (Int32, Int32) -> Void)?

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-secondary-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    }

    deinit {
        leaseDescriptors.values.forEach { close($0) }
        try? FileManager.default.removeItem(at: root)
    }

    var stateDirectory: URL { root.appendingPathComponent("state", isDirectory: true) }
    var signals: [(pid: Int32, signal: Int32)] { lock.withLock { recorded } }
    var journalURL: URL { stateDirectory.appendingPathComponent("secondary-messages-pid.json") }

    var journal: SecondaryMessagesIdentity? {
        guard let data = try? Data(contentsOf: journalURL) else { return nil }
        return try? JSONDecoder().decode(SecondaryMessagesIdentity.self, from: data)
    }

    func lockPath(_ pid: Int32) -> String {
        root.appendingPathComponent("beeper-imessage-messages-\(pid)-\(getuid()).lock").path
    }

    @discardableResult
    func add(
        _ pid: Int32, age: TimeInterval = 60, regular: Bool = false, lockFile: Bool = true
    ) -> SecondaryMessagesIdentity {
        let identity = SecondaryMessagesIdentity(pid: pid, startTime: now.timeIntervalSince1970 - age)
        lock.withLock {
            processes[pid] = MessagesProcessFacts(
                pid: pid, startTime: identity.startTime,
                bundleIdentifier: MessagesSecondaryProbe.bundleIdentifier, isRegular: regular
            )
        }
        if lockFile { FileManager.default.createFile(atPath: lockPath(pid), contents: Data()) }
        return identity
    }

    /// Opens the lock file as `owner` and takes Beeper's exclusive `flock` on it.
    func lease(_ pid: Int32, by owner: Int32) {
        let descriptor = open(lockPath(pid), O_RDWR | O_CLOEXEC)
        precondition(descriptor >= 0 && flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        lock.withLock {
            leaseDescriptors[pid] = descriptor
            openPaths[lockPath(pid)] = [owner]
        }
    }

    /// The owner's lease moves to another process (or is released when `owner` is `nil`).
    func transferLease(_ pid: Int32, to owner: Int32?) {
        lock.withLock {
            if owner == nil, let descriptor = leaseDescriptors.removeValue(forKey: pid) { close(descriptor) }
            openPaths[lockPath(pid)] = owner.map { [$0] } ?? []
        }
    }

    /// The hidden instance Beeper launched for this host: its lock is open and leased inside the host.
    @discardableResult
    func launchOwned(_ pid: Int32, age: TimeInterval = 60) -> SecondaryMessagesIdentity {
        let identity = add(pid, age: age)
        lease(pid, by: hostPID)
        return identity
    }

    func ignoreSignals(_ pid: Int32) { lock.withLock { _ = ignored.insert(pid) } }
    func onSignal(_ hook: @escaping @Sendable (Int32, Int32) -> Void) { lock.withLock { signalHook = hook } }

    func writeLegacy(_ name: String, single: SecondaryMessagesIdentity?, many: [SecondaryMessagesIdentity]) throws {
        func entry(_ identity: SecondaryMessagesIdentity) -> [String: Any] {
            ["pid": identity.pid, "startTimeEpochSeconds": identity.startTime]
        }
        var object: [String: Any] = ["hostPid": 7, "updatedAt": "earlier", "secondaryProcesses": many.map(entry)]
        if let single { object["secondaryMessages"] = entry(single) }
        try JSONSerialization.data(withJSONObject: object).write(to: stateDirectory.appendingPathComponent(name))
    }

    func makeProbe() -> MessagesSecondaryProbe {
        MessagesSecondaryProbe(
            messagesProcesses: { [self] in lock.withLock { Array(processes.values) } },
            process: { [self] pid in lock.withLock { processes[pid] } },
            startTime: { [self] pid in lock.withLock { processes[pid]?.startTime } },
            holders: { [self] path in lock.withLock { openPaths[path] ?? [] } },
            signal: { [self] pid, signal in
                let hook = lock.withLock { () -> (@Sendable (Int32, Int32) -> Void)? in
                    guard processes[pid] != nil else { return nil }
                    recorded.append((pid, signal))
                    if !ignored.contains(pid) { processes[pid] = nil }
                    return signalHook
                }
                hook?(pid, signal)
                return 0
            },
            isScreenLocked: { false },
            now: { [self] in now },
            currentPID: hostPID,
            currentUID: getuid(),
            lockDirectory: root,
            stateDirectory: stateDirectory,
            exitPolls: 2,
            exitPollMicroseconds: 0
        )
    }
}

@Suite("Messages secondary lifecycle (single-PID, lease-safe)")
struct LiveSecondaryMessagesRuntimeTests {
    func coordinator(
        _ env: SimulatedMessagesProcesses, idle: String = "2h",
        watch: MessagesWatchBroadcaster = MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine())
    ) -> MessagesHostCoordinator {
        MessagesHostCoordinator(
            readEngine: FixtureMessagesReadEngine(), writeEngine: FixtureMessagesWriteEngine(), watchBroadcaster: watch,
            contactResolver: ContactResolver(store: FixtureContactStore(status: .granted)), probe: env.makeProbe(),
            config: SmithConfig(messages: CobbleMessagesConfig(secondaryIdleTimeout: idle))
        )
    }

    /// A real write in which Beeper launches `launch` (if any) on this host's behalf.
    func write(_ coordinator: MessagesHostCoordinator, launch: (@Sendable () -> Void)? = nil) async throws {
        _ = try await coordinator.performWrite(dryRun: false) { _, _ in
            launch?()
            return 0
        }
    }

    @Test("Journals only the secondary whose Beeper lock this host holds, atomically as { pid, startTime }")
    func correlatedLaunchProvenanceAndAtomicJournal() async throws {
        let env = try SimulatedMessagesProcesses()
        env.add(41_001)
        env.lease(41_001, by: 777)
        env.add(41_002, regular: true)
        let host = coordinator(env)
        _ = try await host.performWrite(dryRun: true) { _, _ in 0 }
        #expect(env.journal == nil && !host.isSecondaryActive)

        let owned = SecondaryMessagesIdentity(pid: 41_003, startTime: env.now.timeIntervalSince1970 - 1)
        try await write(host) { env.launchOwned(41_003, age: 1) }
        #expect(env.journal == owned && host.isSecondaryActive)
        let files = try FileManager.default.contentsOfDirectory(atPath: env.stateDirectory.path)
        #expect(files == ["secondary-messages-pid.json"])
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: env.journalURL)) as? [String: Any]
        #expect(Set((json ?? [:]).keys) == ["pid", "startTime"])
        #expect(env.signals.isEmpty)
    }

    @Test("A 0s idle timeout releases the owned secondary under Beeper's in-host lease; never keeps it")
    func shortAndNeverIdleTimeouts() async throws {
        let env = try SimulatedMessagesProcesses()
        let host = coordinator(env, idle: "never")
        try await write(host) { env.launchOwned(41_011) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(host.isSecondaryActive && env.signals.isEmpty)

        let shortEnv = try SimulatedMessagesProcesses()
        let short = coordinator(shortEnv, idle: "0s")
        try await write(short) { shortEnv.launchOwned(41_012) }
        #expect(try await eventually { !short.isSecondaryActive })
        #expect(shortEnv.signals.map(\.pid) == [41_012] && shortEnv.signals.map(\.signal) == [SIGTERM])
        #expect(shortEnv.journal == nil)
        #expect(CobbleMessagesConfig().resolvedSecondaryIdleSeconds == 7_200)
    }
}

extension LiveSecondaryMessagesRuntimeTests {
    @Test("A held lease is re-verified before SIGKILL: a foreign takeover blocks it, a release hands it to us")
    func leaseVerifiedBeforeBothSignals() async throws {
        let env = try SimulatedMessagesProcesses()
        let host = coordinator(env)
        try await write(host) { env.launchOwned(41_021) }
        env.ignoreSignals(41_021)
        env.onSignal { pid, signal in if signal == SIGTERM { env.transferLease(pid, to: 777) } }
        await #expect(throws: POSIXError.self) { try await host.shutdown() }
        #expect(env.signals.map(\.signal) == [SIGTERM])
        #expect(env.journal != nil && host.isSecondaryActive)

        let released = try SimulatedMessagesProcesses()
        let other = coordinator(released)
        try await write(other) { released.launchOwned(41_022) }
        released.ignoreSignals(41_022)
        released.onSignal { pid, signal in if signal == SIGTERM { released.transferLease(pid, to: nil) } }
        await #expect(throws: POSIXError.self) { try await other.shutdown() }
        #expect(released.signals.map(\.signal) == [SIGTERM, SIGKILL])
    }

    @Test("Recovery never signals a reused PID, a regular app, a foreign lease or an unjournaled process")
    func recoveryRefusesUnprovableTargets() throws {
        let env = try SimulatedMessagesProcesses()
        let stale = SecondaryMessagesIdentity(pid: 41_031, startTime: env.now.timeIntervalSince1970 - 500)
        env.add(41_031, age: 30, lockFile: false)
        try JSONEncoder().encode(stale).write(to: env.journalURL)
        MessagesHostCoordinator.forceCleanup(probe: env.makeProbe())
        #expect(env.signals.isEmpty && env.journal == nil)

        let regular = env.add(41_032, regular: true)
        let foreign = env.add(41_033)
        env.lease(41_033, by: 777)
        env.add(41_034)
        try env.writeLegacy("permission-host-messages.json", single: regular, many: [foreign])
        MessagesHostCoordinator.forceCleanup(probe: env.makeProbe())
        #expect(env.signals.isEmpty)
        #expect(FileManager.default.fileExists(atPath: env.stateDirectory.appendingPathComponent(
            "permission-host-messages.json").path))
        #expect(MessagesHostCoordinator.orphanedSecondaryPIDs(probe: env.makeProbe()) == [41_034])
    }

    @Test("Legacy secondaryMessages, secondaryProcesses and direct journals are unioned, drained and removed")
    func legacyJournalMigration() async throws {
        let env = try SimulatedMessagesProcesses()
        let (first, second, direct) = (env.add(41_041), env.add(41_042), env.add(41_043))
        let leased = env.add(41_044)
        env.lease(41_044, by: 777)
        try env.writeLegacy("permission-host-messages.json", single: first, many: [second, first])
        try env.writeLegacy("direct-messages-9.json", single: nil, many: [direct])
        try env.writeLegacy("permission-host-messages-direct-8.json", single: leased, many: [])
        try await write(coordinator(env))
        #expect(Set(env.signals.map(\.pid)) == [41_041, 41_042, 41_043])
        let left = try FileManager.default.contentsOfDirectory(atPath: env.stateDirectory.path)
        #expect(left == ["permission-host-messages-direct-8.json"])
    }

    @Test("onForceCleanup drains a dead host's journal synchronously within a bounded exit poll")
    func boundedSynchronousForceCleanup() throws {
        let env = try SimulatedMessagesProcesses()
        let owned = env.add(41_051)
        try JSONEncoder().encode(owned).write(to: env.journalURL)
        let stuck = env.add(41_052)
        env.ignoreSignals(41_052)
        try env.writeLegacy("direct-messages-1.json", single: stuck, many: [])
        let started = ContinuousClock.now
        MessagesHostCoordinator.forceCleanup(probe: env.makeProbe())
        #expect(ContinuousClock.now - started < .seconds(1))
        #expect(env.signals.map(\.pid) == [41_051, 41_052, 41_052])
        #expect(env.journal == nil)
        let retained = env.stateDirectory.appendingPathComponent("direct-messages-1.json")
        #expect(FileManager.default.fileExists(atPath: retained.path))
    }

    @Test("Idle disposal of the secondary leaves an attached watch stream running")
    func idleDisposalKeepsLiveWatch() async throws {
        let env = try SimulatedMessagesProcesses()
        let broadcaster = MessagesWatchBroadcaster(upstream: FixtureMessagesWatchEngine())
        let host = coordinator(env, idle: "0s", watch: broadcaster)
        let service = MessagesWatchService(watchEngine: broadcaster, readEngine: FixtureMessagesReadEngine())
        let (stream, stop) = AsyncStream.makeStream(of: Void.self)
        let watch = Task {
            try await service.run(
                MessagesWatchOptions(debounceMilliseconds: 0), emit: { _ in },
                waitUntilCancelled: { for await _ in stream {} }
            )
        }
        #expect(try await eventually { broadcaster.subscriberCount == 1 })
        try await write(host) { env.launchOwned(41_061) }
        #expect(try await eventually { !host.isSecondaryActive })
        #expect(broadcaster.subscriberCount == 1)
        stop.finish()
        #expect(try await watch.value == .success)
    }
}

private func eventually(_ condition: @Sendable () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}
