import AppKit
import Darwin
import Foundation
import SmithCore
import SmithSQLite
import SQLite3

/// Finds `NoteStore.sqlite` and opens the one passive read snapshot a command runs against.
///
/// With `-shm` present the store is read as a normal read-only WAL snapshot. After a clean quit (`-shm` absent)
/// it is read with `immutable=1` only while Notes is not running, `-wal` is absent or empty, and the store
/// file's identity, size and modification time are the same before and after the read.
struct NotesStoreLocator {
    static let testStoreRootKey = "COBBLE_NOTES_TEST_STORE_ROOT"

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

    static func defaultStoreRootURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = environment[testStoreRootKey], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Group Containers/group.com.apple.notes", isDirectory: true)
    }

    func withSnapshot<T>(
        requireWAL: Bool = false, checkPermissions: Bool = true, _ body: (NotesSQLSnapshot) throws -> T
    ) throws -> T {
        if checkPermissions {
            let access = environment.inspectSnapshot(executionMode: .permissionHost).permissions.fullDiskAccess
            if access == .denied || access == .restricted { throw NotesErrors.fullDiskAccessRequired }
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
        guard StoreFingerprint(path: path) == before, Self.byteSize(path + "-wal") == 0 else {
            throw NotesErrors.storeNotReady("The Notes store changed while it was being read.")
        }
        return try outcome.get()
    }

    private func cleanShutdownFingerprint(at path: String) throws -> StoreFingerprint {
        guard Self.byteSize(path + "-wal") == 0 else {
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
        let connection = try NotesImmutableConnection(path: path)
        return try body(NotesSQLSnapshot { sql, bindings in try connection.query(sql, bindings) })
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

    private static func byteSize(_ path: String) -> Int64 {
        var info = stat()
        return stat(path, &info) == 0 ? Int64(info.st_size) : 0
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

/// Read-only `immutable=1` connection for the guarded clean-shutdown read. `SmithSQLite` opens plain paths
/// only, and a plain read-only open of a WAL store would create `-shm` and `-wal` inside the Notes container.
private final class NotesImmutableConnection {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private let handle: OpaquePointer

    init(path: String) throws {
        let escaped = path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "?", with: "%3f")
            .replacingOccurrences(of: "#", with: "%23")
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        let code = sqlite3_open_v2("file:" + escaped + "?immutable=1", &opened, flags, nil)
        let reason = opened.map { sqlite3_system_errno($0) } ?? errno
        guard code == SQLITE_OK, let opened else {
            sqlite3_close(opened)
            if reason == EACCES || reason == EPERM { throw NotesErrors.fullDiskAccessRequired }
            throw NotesErrors.storeNotReady("The Notes store could not be opened.")
        }
        handle = opened
    }

    deinit {
        sqlite3_close(handle)
    }

    func query(_ sql: String, _ bindings: [SmithSQLiteValue]) throws -> [NotesSQLRow] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            sqlite3_finalize(prepared)
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            guard bind(value, at: Int32(index + 1), to: statement) == SQLITE_OK else { throw failure() }
        }
        let count = sqlite3_column_count(statement)
        let names = (0..<count).map { sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "" }
        var rows: [NotesSQLRow] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                var values: [String: SmithSQLiteValue] = [:]
                for index in 0..<count where values[names[Int(index)]] == nil {
                    values[names[Int(index)]] = value(of: statement, at: index)
                }
                rows.append(NotesSQLRow(values: values))
            case SQLITE_DONE:
                return rows
            default:
                throw failure()
            }
        }
    }

    private func failure() -> SmithError {
        let reason = sqlite3_system_errno(handle)
        if reason == EACCES || reason == EPERM { return NotesErrors.fullDiskAccessRequired }
        return NotesErrors.readFailed(String(cString: sqlite3_errmsg(handle)))
    }

    private func bind(_ value: SmithSQLiteValue, at index: Int32, to statement: OpaquePointer) -> Int32 {
        switch value {
        case .null:
            sqlite3_bind_null(statement, index)
        case let .integer(number):
            sqlite3_bind_int64(statement, index, number)
        case let .real(number):
            sqlite3_bind_double(statement, index, number)
        case let .text(text):
            sqlite3_bind_text(statement, index, text, -1, Self.transient)
        case let .blob(data):
            data.withUnsafeBytes { bytes in
                sqlite3_bind_blob(statement, index, bytes.baseAddress, Int32(bytes.count), Self.transient)
            }
        }
    }

    private func value(of statement: OpaquePointer, at index: Int32) -> SmithSQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            guard let bytes = sqlite3_column_text(statement, index) else { return .null }
            let count = Int(sqlite3_column_bytes(statement, index))
            let buffer = UnsafeRawBufferPointer(start: bytes, count: max(0, count))
            return .text(String(bytes: buffer, encoding: .utf8) ?? String(cString: bytes))
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, index))
            guard count > 0, let bytes = sqlite3_column_blob(statement, index) else { return .blob(Data()) }
            return .blob(Data(bytes: bytes, count: count))
        default:
            return .null
        }
    }
}
