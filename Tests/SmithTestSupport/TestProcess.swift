import Foundation
import Darwin

package struct TestProcessOutput: Sendable {
    package let exitCode: Int32
    package let stdout: String
    package let stderr: String
}

private actor SubprocessGate {
    private var availableSlots = ProcessInfo.processInfo.environment["CI"] == nil ? 4 : 3
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func withSlot<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async rethrows -> Value {
        if availableSlots > 0 {
            availableSlots -= 1
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
        defer {
            if waiters.isEmpty {
                availableSlots += 1
            } else {
                waiters.removeFirst().resume()
            }
        }
        return try await operation()
    }
}

package enum TestProcess {
    private static let gate = SubprocessGate()

    package static func withSlot<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async rethrows -> Value {
        try await gate.withSlot(operation)
    }

    package static func run(
        executable: URL, arguments: [String], environment: [String: String]? = nil,
        workingDirectory: URL? = nil, mergeStandardError: Bool = false, standardInput: FileHandle? = nil,
        timeout: Duration = .seconds(120)
    ) async throws -> TestProcessOutput {
        try await gate.withSlot {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        try runSync(executable: executable, arguments: arguments, environment: environment,
                                    workingDirectory: workingDirectory, mergeStandardError: mergeStandardError,
                                    standardInput: standardInput, timeout: timeout)
                    })
                }
            }
        }
    }

    package static func runSync(
        executable: URL, arguments: [String], environment: [String: String]? = nil,
        workingDirectory: URL? = nil, mergeStandardError: Bool = false, standardInput: FileHandle? = nil,
        timeout: Duration = .seconds(120)
    ) throws -> TestProcessOutput {
        // Anonymous files capture both streams without pipe backpressure or waiting for descendants to close a pipe.
        let stdout = try captureFile()
        let stderr = mergeStandardError ? stdout : try captureFile()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environmentAvoidingScratchLock(arguments: arguments, environment: environment)
        process.currentDirectoryURL = workingDirectory
        if let standardInput { process.standardInput = standardInput }
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let pid = process.processIdentifier
        let group = getpgid(pid) == pid || (getpgid(pid) == -1 && kill(-pid, 0) == 0)
        let finished = wait(timeout: timeout) { !process.isRunning }
        stop(process, group: group)
        guard finished else { throw POSIXError(.ETIMEDOUT) }
        return try TestProcessOutput(exitCode: process.terminationStatus, stdout: read(stdout),
                                     stderr: mergeStandardError ? "" : read(stderr))
    }

    /// `swift test` holds the package's scratch-directory lock for its whole run, so a `swift package` query
    /// started by a test would wait on that lock until it timed out. Such a query only reads the manifest,
    /// so it gets a scratch directory of its own.
    private static func environmentAvoidingScratchLock(
        arguments: [String], environment: [String: String]?
    ) -> [String: String]? {
        guard arguments.starts(with: ["swift", "package"]) else { return environment }
        var resolved = environment ?? ProcessInfo.processInfo.environment
        if resolved["SWIFTPM_BUILD_DIR"] == nil {
            resolved["SWIFTPM_BUILD_DIR"] = FileManager.default.temporaryDirectory
                .appendingPathComponent("cobble-swiftpm-queries", isDirectory: true).path
        }
        return resolved
    }

    private static func wait(timeout: Duration, until finished: () -> Bool) -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !finished() && ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return finished()
    }

    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        stop(process, group: getpgid(process.processIdentifier) == process.processIdentifier)
    }

    private static func stop(_ process: Process, group: Bool) {
        let target = group ? -process.processIdentifier : process.processIdentifier
        func finished() -> Bool {
            !process.isRunning && (!group || (kill(target, 0) == -1 && errno == ESRCH))
        }
        guard !finished() else { return }
        kill(target, SIGTERM)
        if !wait(timeout: .milliseconds(250), until: finished) {
            kill(target, SIGKILL)
            _ = wait(timeout: .seconds(2), until: finished)
        }
    }

    private static func captureFile() throws -> FileHandle {
        guard let file = tmpfile() else { throw POSIXError(.EIO) }
        defer { fclose(file) }
        let descriptor = fcntl(fileno(file), F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw POSIXError(.EMFILE) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private static func read(_ file: FileHandle) throws -> String {
        let count = try file.seekToEnd()
        try file.seek(toOffset: 0)
        return String(data: try file.read(upToCount: Int(count)) ?? Data(), encoding: .utf8) ?? ""
    }
}
