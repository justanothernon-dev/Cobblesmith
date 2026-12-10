import AppKit
import Darwin
import Foundation
import SmithCore
import SmithSQLite

/// Finds `NoteStore.sqlite` and opens the one passive read snapshot a command runs against.
///
/// With `-shm` present the store is read as a normal read-only WAL snapshot. After a clean quit (`-shm` absent)
/// it is read with `immutable=1` only while Notes is not running, `-wal` is absent or empty, and the store
/// file's identity, size and modification time are the same before and after the read.
struct NotesStoreLocator {
    let storeRootURL: URL
    private let environment: any SystemEnvironment
    private let isNotesAppRunning: @Sendable () -> Bool

    init(_ configuration: NotesServiceConfiguration) {
        storeRootURL = configuration.storeRootURL ?? Self.defaultStoreRootURL()
        environment = configuration.environment
        isNotesAppRunning = configuration.isNotesAppRunning ?? {
            !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Notes").isEmpty
        }
    }

    static func defaultStoreRootURL() -> URL {
        SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Group Containers/group.com.apple.notes", isDirectory: true)
    }

    func withSnapshot<T>(
        requireWAL: Bool = false, checkPermissions: Bool = true, _ body: (NotesSQLSnapshot) throws -> T
    ) throws -> T {
        if checkPermissions {
            let access = environment.inspectSnapshot(executionMode: .permissionHost).permissions.fullDiskAccess
            if access != .granted { throw NotesErrors.fullDiskAccessRequired }
        }

        let path = storeRootURL.appendingPathComponent("NoteStore.sqlite").path
        if Self.exists(path + "-shm") {
            return try walSnapshot(at: path, polling: requireWAL, body)
        }
        if requireWAL { throw NotesErrors.storeNotReady("The Notes WAL is not open.") }
        let before = try cleanShutdownFingerprint(at: path)
        let outcome = Result { try immutableSnapshot(at: path, body) }
        // Notes launched during the read: its WAL now holds the truth, so read once more in WAL mode.
        if Self.exists(path + "-shm") { return try walSnapshot(at: path, body) }
        guard StoreFingerprint(path: path) == before, try Self.sidecarSize(path + "-wal") == 0 else {
            throw NotesErrors.storeNotReady("The Notes store changed while it was being read.")
        }
        return try outcome.get()
    }

    private func cleanShutdownFingerprint(at path: String) throws -> StoreFingerprint {
        guard try Self.sidecarSize(path + "-wal") == 0 else {
            throw NotesErrors.storeNotReady("The Notes store has changes that Notes has not finished saving.")
        }
        guard !isNotesAppRunning() else {
            throw NotesErrors.storeNotReady("Notes is starting and its store is not ready yet.")
        }
        guard let fingerprint = StoreFingerprint(path: path) else {
            if errno == EACCES || errno == EPERM { throw NotesErrors.fullDiskAccessRequired }
            throw NotesErrors.storeNotReady("The Notes store was not found on this Mac.")
        }
        return fingerprint
    }

    private func walSnapshot<T>(at path: String, polling: Bool = false,
                                _ body: (NotesSQLSnapshot) throws -> T) throws -> T {
        do {
            let policy = polling ? SmithSQLitePolicy(busyTimeoutMilliseconds: 0, maxBusyRetries: 0) : .default
            return try SmithSQLiteDatabase.withSnapshot(at: path, policy: policy) { connection in
                try body(NotesSQLSnapshot { sql, bindings in
                    try connection.query(sql, bindings: bindings) { NotesSQLRow($0) }
                })
            }
        } catch let error as SmithSQLiteError {
            throw Self.translate(error)
        }
    }

    private func immutableSnapshot<T>(at path: String, _ body: (NotesSQLSnapshot) throws -> T) throws -> T {
        do {
            let policy = SmithSQLitePolicy(
                busyTimeoutMilliseconds: 0,
                maxBusyRetries: 0,
                useDeferredSnapshotTransaction: false,
                immutable: true
            )
            return try SmithSQLiteDatabase.withSnapshot(at: path, policy: policy) { connection in
                try body(NotesSQLSnapshot { sql, bindings in
                    try connection.query(sql, bindings: bindings) { NotesSQLRow($0) }
                })
            }
        } catch let error as SmithSQLiteError {
            throw Self.translate(error)
        }
    }

    private static func translate(_ error: SmithSQLiteError) -> SmithError {
        switch error {
        case .permissionDenied:
            NotesErrors.fullDiskAccessRequired
        case .notFound:
            NotesErrors.storeNotReady("The Notes store was not found on this Mac.")
        case .busy:
            NotesErrors.storeNotReady("The Notes store is busy.")
        case .notReadOnly:
            NotesErrors.readFailed("the store did not open read-only.")
        case let .unavailable(_, _, _, message), let .readOnlyViolation(_, message), let .queryFailed(_, message):
            NotesErrors.readFailed(message)
        }
    }

    private static func exists(_ path: String) -> Bool {
        access(path, F_OK) == 0
    }

    /// An absent sidecar is empty. One that cannot be inspected may hold unsaved changes, so it is refused.
    private static func sidecarSize(_ path: String) throws -> Int64 {
        var info = stat()
        if stat(path, &info) == 0 { return Int64(info.st_size) }
        guard errno == ENOENT else {
            throw NotesErrors.storeNotReady("The Notes write-ahead log could not be inspected.")
        }
        return 0
    }
}

/// `stat()` identity of `NoteStore.sqlite` compared before and after an `immutable=1` read.
private struct StoreFingerprint: Equatable {
    let device: Int64
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = Int64(info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        modifiedNanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }
}
