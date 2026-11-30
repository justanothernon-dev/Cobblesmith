import Darwin
import Foundation
import GrannyCore

enum HostTestFixture {
    static func makeShortDir(prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gph-\(prefix)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func paths(in dir: URL, prefix: String = "host") -> PermissionHostPaths {
        PermissionHostPaths(
            socketURL: dir.appendingPathComponent("\(prefix).sock", isDirectory: false),
            stateURL: dir.appendingPathComponent("\(prefix).json", isDirectory: false)
        )
    }

    static func readRequest(commit: String, cwd: String, tty: Bool = false) -> PermissionHostWireRequest {
        PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: commit,
            callerCwd: cwd, callerInteractiveTTY: tty, arguments: ["doctor"]
        )
    }

    static func writeRequest(commit: String, cwd: String) -> PermissionHostWireRequest {
        PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite, buildCommit: commit,
            callerCwd: cwd, callerInteractiveTTY: false, arguments: ["messages", "send"]
        )
    }

    static func streamRequest(commit: String, cwd: String) -> PermissionHostWireRequest {
        PermissionHostWireRequest(
            kind: .streaming, lane: .concurrent, buildCommit: commit,
            callerCwd: cwd, callerInteractiveTTY: false, arguments: ["messages", "watch"]
        )
    }

    static func posixMode(_ path: String) -> mode_t? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mode & 0o777
    }

    static func waitUntil(timeout: Duration, condition: @Sendable () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    static func grannyExecutable() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for path in [".build/arm64-apple-macosx/debug/granny", ".build/debug/granny"] {
            let binary = root.appendingPathComponent(path)
            if FileManager.default.isExecutableFile(atPath: binary.path) { return binary }
        }
        throw GrannyError(code: "binary_not_found", message: "Built granny executable not found.")
    }

    static func runCLI(
        executable: URL, arguments: [String], home: String?
    ) throws -> (exitCode: Int32, stdout: String) {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let home {
            var env = ProcessInfo.processInfo.environment
            env["HOME"] = home
            process.environment = env
        }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

final class ConcurrencyTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var activeWrites = 0
    private var peakWrites = 0
    private var readsDuringWrite = 0

    var isWriteActive: Bool { lock.withLock { activeWrites > 0 } }
    var maxConcurrentWrites: Int { lock.withLock { peakWrites } }
    var readsCompletedDuringWrite: Int { lock.withLock { readsDuringWrite } }

    func enterWrite() {
        lock.withLock {
            activeWrites += 1
            peakWrites = max(peakWrites, activeWrites)
        }
    }

    func leaveWrite() { lock.withLock { activeWrites -= 1 } }
    func recordRead(duringWrite: Bool) { lock.withLock { if duringWrite { readsDuringWrite += 1 } } }
}

final class StreamSignalState: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var cancelled = false

    var lineCount: Int { lock.withLock { lines.count } }
    var wasCancelled: Bool { lock.withLock { cancelled } }
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    func markCancelled() { lock.withLock { cancelled = true } }
}

final class RotationTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var disposes = 0
    private var spawns = 0
    private var lineSeen = false
    private var closed = false
    private var held: [PermissionHostServer] = []

    var disposeCount: Int { lock.withLock { disposes } }
    var spawnCount: Int { lock.withLock { spawns } }
    var sawStreamLine: Bool { lock.withLock { lineSeen } }
    var streamClosed: Bool { lock.withLock { closed } }

    func incrementDispose() { lock.withLock { disposes += 1 } }
    func incrementSpawn() { lock.withLock { spawns += 1 } }
    func markStreamLine() { lock.withLock { lineSeen = true } }
    func markStreamClosed() { lock.withLock { closed = true } }
    func hold(_ server: PermissionHostServer) { lock.withLock { held.append(server) } }
}

final class ReloadObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Int?

    var last: Int? { lock.withLock { latest } }
    func record(_ seconds: Int?) { lock.withLock { latest = seconds } }
}
