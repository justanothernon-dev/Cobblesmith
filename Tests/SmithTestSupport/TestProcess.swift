import Foundation
import Synchronization

package struct TestProcessOutput: Sendable {
    package let exitCode: Int32
    package let stdout: String
    package let stderr: String
}

private actor SubprocessGate {
    private var availableSlots = ProcessInfo.processInfo.environment["CI"] == nil ? 4 : 1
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

    package static func run(
        executable: URL, arguments: [String], environment: [String: String]? = nil,
        workingDirectory: URL? = nil, mergeStandardError: Bool = false, standardInput: FileHandle? = nil
    ) async throws -> TestProcessOutput {
        try await gate.withSlot {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    let process = Process()
                    process.executableURL = executable
                    process.arguments = arguments
                    process.environment = environment
                    process.currentDirectoryURL = workingDirectory
                    if let standardInput { process.standardInput = standardInput }

                    let stdout = Pipe()
                    let stderr = mergeStandardError ? stdout : Pipe()
                    process.standardOutput = stdout
                    process.standardError = stderr
                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: error)
                        return
                    }

                    // A child can fill either pipe before it exits. Drain both while it runs.
                    let readers = DispatchGroup()
                    let errorText = Mutex("")
                    if !mergeStandardError {
                        DispatchQueue.global(qos: .utility).async(group: readers) {
                            let text = read(stderr)
                            errorText.withLock { $0 = text }
                        }
                    }
                    let output = read(stdout)
                    readers.wait()
                    // Keep Foundation's exit wait on the worker that launched the process.
                    process.waitUntilExit()
                    continuation.resume(returning: TestProcessOutput(
                        exitCode: process.terminationStatus, stdout: output, stderr: errorText.withLock { $0 }
                    ))
                }
            }
        }
    }

    private static func read(_ pipe: Pipe) -> String {
        String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
