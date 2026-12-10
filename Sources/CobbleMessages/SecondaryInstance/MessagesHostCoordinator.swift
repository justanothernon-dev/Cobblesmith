import AppKit
import CoreGraphics
import Darwin
import Foundation
import SmithCore
import SmithIdentity

/// The one hidden `Messages.app` this host launched, journaled as `{ pid, startTime }`.
struct SecondaryMessagesIdentity: Codable, Sendable, Hashable {
    let pid: Int32
    let startTime: Double
}

struct MessagesProcessFacts: Sendable, Equatable {
    let pid: Int32
    let startTime: Double
    let bundleIdentifier: String?
    let isRegular: Bool
}

/// Every process, file-lock and clock fact the secondary tracker reads or acts on.
struct MessagesSecondaryProbe: Sendable {
    static let bundleIdentifier = "com.apple.MobileSMS"

    var messagesProcesses: @Sendable () -> [MessagesProcessFacts]
    var process: @Sendable (Int32) -> MessagesProcessFacts?
    var startTime: @Sendable (Int32) -> Double?
    var holders: @Sendable (String) -> Set<Int32>
    var signal: @Sendable (Int32, Int32) -> Int32 // 0 or kill(2)'s errno
    var isScreenLocked: @Sendable () -> Bool
    var now: @Sendable () -> Date
    var currentPID: Int32
    var currentUID: uid_t
    var lockDirectory: URL
    var stateDirectory: URL
    var exitPolls = 20
    var exitPollMicroseconds: UInt32 = 50_000

}

/// `permission-host-messages.json` and per-process direct journals written by earlier hosts.
private struct LegacySecondaryJournal: Decodable {
    struct Entry: Decodable {
        let pid: Int32
        let startTimeEpochSeconds: Double
    }
    let secondaryMessages: Entry?
    let secondaryProcesses: [Entry]?
}

/// Lease-safe lifecycle of the single hidden `Messages.app`: positive launch provenance from this host's own
/// open Beeper lock, an atomic `{ pid, startTime }` journal, legacy journal migration, and a verified held
/// exclusive `flock` plus identity revalidation before every `SIGTERM` and `SIGKILL`.
struct MessagesSecondaryTracker: Sendable {
    typealias Journal = (url: URL, identities: [SecondaryMessagesIdentity])
    static let journalName = "secondary-messages-pid.json"
    /// Protects a just-launched secondary during Beeper's launch-to-lease window from orphan reports.
    static let minimumOrphanAgeSeconds: TimeInterval = 5

    let probe: MessagesSecondaryProbe

    var journalURL: URL { probe.stateDirectory.appendingPathComponent(Self.journalName, isDirectory: false) }

    func lockPath(_ pid: Int32) -> String {
        probe.lockDirectory.appendingPathComponent("beeper-imessage-messages-\(pid)-\(probe.currentUID).lock").path
    }

    func isGone(_ identity: SecondaryMessagesIdentity) -> Bool {
        probe.startTime(identity.pid) != identity.startTime
    }

    /// The hidden Messages process whose Beeper lock this host holds open, never an unrelated launch.
    func observeOwnedSecondary() -> SecondaryMessagesIdentity? {
        probe.messagesProcesses()
            .filter { $0.bundleIdentifier == MessagesSecondaryProbe.bundleIdentifier && !$0.isRegular }
            .filter { probe.holders(lockPath($0.pid)).contains(probe.currentPID) }
            .max { $0.startTime < $1.startTime }
            .map { SecondaryMessagesIdentity(pid: $0.pid, startTime: $0.startTime) }
    }

    /// Writes the journal inside a verified non-symlink state directory via `openat`/`renameat`.
    func persist(_ identity: SecondaryMessagesIdentity) throws {
        if let existing = read(journalURL, as: SecondaryMessagesIdentity.self), existing != identity,
           !isGone(existing) { return }
        let dirFD = try openStateDirectory(create: true)
        defer { close(dirFD) }
        let data = try JSONEncoder().encode(identity)
        let tempName = ".\(Self.journalName).\(UUID().uuidString).tmp"
        let fileFD = openat(dirFD, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fileFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var failed = true
        defer {
            close(fileFD)
            if failed { _ = unlinkat(dirFD, tempName, 0) }
        }
        try FileHandle(fileDescriptor: fileFD, closeOnDealloc: false).write(contentsOf: data)
        guard renameat(dirFD, tempName, dirFD, Self.journalName) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        failed = false
    }

    func removeJournal(ifMatching identity: SecondaryMessagesIdentity) {
        if read(journalURL, as: SecondaryMessagesIdentity.self) == identity {
            unlinkFromStateDirectory(Self.journalName)
        }
    }

    /// The current journal plus every legacy one, unioning legacy `secondaryMessages` and `secondaryProcesses`.
    func journals() -> [Journal] {
        guard let dirFD = try? openStateDirectory(create: false) else { return [] }
        defer { close(dirFD) }
        var found: [Journal] = read(in: dirFD, name: Self.journalName, as: SecondaryMessagesIdentity.self)
            .map { [(journalURL, [$0])] } ?? []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: probe.stateDirectory.path)) ?? []
        for name in names.sorted() where Self.isLegacyJournalName(name) {
            guard let legacy = read(in: dirFD, name: name, as: LegacySecondaryJournal.self) else { continue }
            let entries = (legacy.secondaryMessages.map { [$0] } ?? []) + (legacy.secondaryProcesses ?? [])
            let ids = entries.map { SecondaryMessagesIdentity(pid: $0.pid, startTime: $0.startTimeEpochSeconds) }
            found.append((probe.stateDirectory.appendingPathComponent(name), Set(ids).sorted { $0.pid < $1.pid }))
        }
        return found
    }

    func settle(_ journal: Journal, retained: [SecondaryMessagesIdentity]) {
        if retained.isEmpty { unlinkFromStateDirectory(journal.url.lastPathComponent) }
    }

    static func isLegacyJournalName(_ name: String) -> Bool {
        name == "permission-host-messages.json" || (name.hasSuffix(".json")
            && (name.hasPrefix("direct-messages-") || name.hasPrefix("permission-host-messages-direct-")))
    }

    private func openStateDirectory(create: Bool) throws -> Int32 {
        let path = probe.stateDirectory.path
        var info = stat()
        if create, lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try FileManager.default.createDirectory(
                at: probe.stateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
        let dirFD = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard fstat(dirFD, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == probe.currentUID else {
            close(dirFD); throw POSIXError(.EACCES)
        }
        return dirFD
    }

    private func unlinkFromStateDirectory(_ name: String) {
        guard let dirFD = try? openStateDirectory(create: false) else { return }
        defer { close(dirFD) }; _ = unlinkat(dirFD, name, 0)
    }

    private func read<T: Decodable>(_ url: URL, as type: T.Type) -> T? {
        guard let dirFD = try? openStateDirectory(create: false) else { return nil }
        defer { close(dirFD) }; return read(in: dirFD, name: url.lastPathComponent, as: type)
    }

    private func read<T: Decodable>(in dirFD: Int32, name: String, as type: T.Type) -> T? {
        let descriptor = openat(dirFD, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == probe.currentUID,
              let data = try? handle.readToEnd() else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Terminates one identity under a verified lease, polling its exit with `Task.sleep`.
    func terminate(_ identity: SecondaryMessagesIdentity) async -> Bool {
        var lease: Int32?
        defer { if let lease { close(lease) } }
        for signal in [SIGTERM, SIGKILL] {
            if let finished = step(identity, signal, lease: &lease) { return finished }
            for _ in 0..<probe.exitPolls where !isGone(identity) {
                try? await Task.sleep(for: .microseconds(Int(probe.exitPollMicroseconds)))
            }
        }
        return isGone(identity)
    }

    /// The same sequence with a short bounded synchronous exit poll, for `onForceCleanup`.
    func terminateSynchronously(_ identity: SecondaryMessagesIdentity) -> Bool {
        var lease: Int32?
        defer { if let lease { close(lease) } }
        for signal in [SIGTERM, SIGKILL] {
            if let finished = step(identity, signal, lease: &lease) { return finished }
            for _ in 0..<probe.exitPolls where !isGone(identity) { usleep(probe.exitPollMicroseconds) }
        }
        return isGone(identity)
    }

    /// Revalidates start time, bundle ID, non-`.regular` activation and the held lease, then signals.
    /// Returns `nil` once signalled, `true` when the process is gone and `false` when it must stay untouched.
    private func step(_ identity: SecondaryMessagesIdentity, _ signal: Int32, lease: inout Int32?) -> Bool? {
        guard !isGone(identity) else { return true }
        guard let facts = probe.process(identity.pid), facts.startTime == identity.startTime,
              facts.bundleIdentifier == MessagesSecondaryProbe.bundleIdentifier, !facts.isRegular,
              holdsLease(identity.pid, lease: &lease) else { return false }
        guard !isGone(identity) else { return true }
        let result = probe.signal(identity.pid, signal)
        return result == 0 ? nil : result == ESRCH
    }

    /// True while this process holds the exclusive `flock` on the validated lock inode: a descriptor acquired
    /// here (kept across both signals), or Beeper's own lease inside this host when no other process has the
    /// lock file open. A lease held anywhere else, or no valid lock file, blocks the signal.
    private func holdsLease(_ pid: Int32, lease: inout Int32?) -> Bool {
        let path = lockPath(pid)
        if let lease { return Self.isOwnedRegularInode(lease, path, uid: probe.currentUID) }
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        guard Self.isOwnedRegularInode(descriptor, path, uid: probe.currentUID) else {
            close(descriptor)
            return false
        }
        var result: Int32
        repeat { result = flock(descriptor, LOCK_EX | LOCK_NB) } while result != 0 && errno == EINTR
        if result == 0 {
            lease = descriptor
            return true
        }
        let busy = errno == EWOULDBLOCK
        close(descriptor)
        return busy && probe.holders(path) == [probe.currentPID]
    }

    private static func isOwnedRegularInode(_ descriptor: Int32, _ path: String, uid: uid_t) -> Bool {
        var held = stat()
        var current = stat()
        return fstat(descriptor, &held) == 0 && lstat(path, &current) == 0 && current.st_mode & S_IFMT == S_IFREG
            && current.st_uid == uid && held.st_dev == current.st_dev && held.st_ino == current.st_ino
    }

    /// Hidden Messages processes with a Beeper lock file of their own generation that no process holds open.
    /// Takes no `flock`, so a foreign lease is never disturbed and never reported.
    func orphanedPIDs() -> [Int32] {
        let now = probe.now().timeIntervalSince1970
        return probe.messagesProcesses().filter { app in
            guard app.bundleIdentifier == MessagesSecondaryProbe.bundleIdentifier, !app.isRegular,
                  now - app.startTime > Self.minimumOrphanAgeSeconds else { return false }
            let path = lockPath(app.pid)
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == probe.currentUID else {
                return false
            }
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
            return modified >= app.startTime - 1 && probe.holders(path).isEmpty
        }.map(\.pid).sorted()
    }
}

/// Coordinates passive Messages reads, shared multi-client watch fan-out, serialized writes and the single
/// hidden `Messages.app`. `lane` orders idle disposal, writes and shutdown, so idle teardown never races a write;
/// it never calls `PlatformAPI.dispose()` and never touches attached `watch` streams.
public final class MessagesHostCoordinator: @unchecked Sendable {
    let watchBroadcaster: MessagesWatchBroadcaster
    let contactResolver: ContactResolver
    private let reads: MessagesReadService
    private let readEngine: any MessagesReadEngine
    private let writeEngine: any MessagesWriteEngine
    private let tracker: MessagesSecondaryTracker
    private let lane = MessagesLane()
    private let lock = NSLock()
    private var config: SmithConfig
    private var owned: SecondaryMessagesIdentity?
    private var recovered = false
    private var lastWrite: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?

    init(
        readEngine: any MessagesReadEngine, writeEngine: any MessagesWriteEngine,
        watchBroadcaster: MessagesWatchBroadcaster, contactResolver: ContactResolver,
        probe: MessagesSecondaryProbe = .live, config: SmithConfig = .default
    ) {
        reads = MessagesReadService(engine: readEngine, contactResolver: contactResolver)
        self.readEngine = readEngine; self.writeEngine = writeEngine
        self.watchBroadcaster = watchBroadcaster; self.contactResolver = contactResolver
        tracker = MessagesSecondaryTracker(probe: probe); self.config = config
    }

    var isSecondaryActive: Bool { lock.withLock { owned != nil } }
    func configDidReload(_ config: SmithConfig) { lock.withLock { self.config = config; scheduleExpiry() } }

    private func scheduleExpiry() {
        timer?.cancel(); timer = nil
        guard let lastWrite, owned != nil, let seconds = config.messages.resolvedSecondaryIdleSeconds else { return }
        timer = Task { [weak self] in
            guard (try? await Task.sleep(until: lastWrite.advanced(by: .seconds(seconds)))) != nil,
                  let self else { return }
            await lane.run {
                guard !Task.isCancelled else { return }
                if await !self.disposeOwnedSecondary() {
                    FileHandle.standardError.write(Data("Could not release the hidden Messages instance.\n".utf8))
                }
                self.lock.withLock { self.lastWrite = nil; self.scheduleExpiry() }
            }
        }
    }

    public func performRead<Value: Sendable>(
        _ operation: @Sendable (MessagesReadService) async throws -> Value
    ) async throws -> Value { try await operation(reads) }

    /// Runs one write on the Write Lane; the lane stays held until the write returns, preventing UI overlap.
    public func performWrite<Value: Sendable>(
        _ operation: @Sendable (MessagesWriteService) async throws -> Value
    ) async throws -> Value {
        try await lane.run {
            try Task.checkCancellation()
            let config = self.lock.withLock { self.lastWrite = nil; self.scheduleExpiry(); return self.config }
            await self.recoverPreviousHostSecondaries()
            defer { self.trackOwnedSecondary() }
            return try await operation(MessagesWriteService(
                writeEngine: self.writeEngine, readEngine: self.readEngine, contactResolver: self.contactResolver,
                isScreenLocked: self.tracker.probe.isScreenLocked, config: config
            ))
        }
    }

    private func recoverPreviousHostSecondaries() async {
        guard lock.withLock({ !recovered }) else { return }
        for journal in tracker.journals() {
            var retained: [SecondaryMessagesIdentity] = []
            for identity in journal.identities where await !tracker.terminate(identity) { retained.append(identity) }
            tracker.settle(journal, retained: retained)
        }
        lock.withLock { recovered = true }
    }

    private func trackOwnedSecondary() {
        let previous = lock.withLock { owned }
        var current = tracker.observeOwnedSecondary()
        if let current, current != previous {
            do { try tracker.persist(current) } catch {
                FileHandle.standardError.write(Data("Could not record the hidden Messages instance: \(error)\n".utf8))
            }
        } else if current == nil, let previous {
            if tracker.isGone(previous) { tracker.removeJournal(ifMatching: previous) } else { current = previous }
        }
        lock.withLock { owned = current; lastWrite = current == nil ? nil : .now; scheduleExpiry() }
    }

    private func disposeOwnedSecondary() async -> Bool {
        guard let identity = lock.withLock({ owned }) else { return true }
        guard await tracker.terminate(identity) else { return false }
        tracker.removeJournal(ifMatching: identity)
        lock.withLock { owned = nil }
        return true
    }

    func shutdown() async throws {
        let released = await lane.run { () async -> Bool in
            self.lock.withLock { self.timer?.cancel() }
            return await self.disposeOwnedSecondary()
        }
        if !released { throw POSIXError(.EBUSY) }
    }

    static func isScreenLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// Quits the user's own Messages and opens it again (`cobble stop-host --restart-messages`).
    @MainActor
    public static func restartPrimaryMessages() async throws {
        let bundle = MessagesSecondaryProbe.bundleIdentifier
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw SmithError(code: "messages_missing", message: "Could not locate Messages.app.")
        }
        let primary = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .filter { $0.activationPolicy == .regular }
        for app in primary where !app.terminate() && !app.isTerminated { throw POSIXError(.EBUSY) }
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

    static func forceCleanup(probe: MessagesSecondaryProbe = .live) {
        let tracker = MessagesSecondaryTracker(probe: probe)
        for journal in tracker.journals() {
            tracker.settle(journal, retained: journal.identities.filter { !tracker.terminateSynchronously($0) })
        }
    }

    static func orphanedSecondaryPIDs(probe: MessagesSecondaryProbe = .live) -> [Int32] {
        MessagesSecondaryTracker(probe: probe).orphanedPIDs()
    }
}
