import Darwin
import Foundation

/// Hidden trailing arguments that carry transport paths from the caller into Granny.app.
enum PermissionHostTrampolineFlag {
    static let prefix = "--_granny-trampoline-"
    static let stdout = prefix + "stdout"
    static let stderr = prefix + "stderr"
    static let exit = prefix + "exit"
    static let stream = prefix + "stream"
    static let pid = prefix + "pid"
    static let all: Set<String> = [stdout, stderr, exit, stream, pid]
}

/// A child invocation split into the original command arguments and its transport paths.
struct PermissionHostTrampolineInvocation {
    let commandArguments: [String]
    let paths: [String: String]

    /// Reads flag/value pairs from the end only, so command text that resembles a flag is never stripped.
    init?(arguments: [String]) {
        var remaining = arguments
        var paths: [String: String] = [:]
        while remaining.count >= 2, PermissionHostTrampolineFlag.all.contains(remaining[remaining.count - 2]) {
            let value = remaining.removeLast()
            paths[remaining.removeLast()] = value
        }
        guard !paths.isEmpty else { return nil }
        self.commandArguments = remaining
        self.paths = paths
    }
}

/// Child-side writers for the one-shot files and the streaming FIFO.
enum PermissionHostTrampolineWriter {
    typealias Execute = ([String], @escaping @Sendable (String) -> Void) throws -> PermissionHostOneShotResult

    typealias AsyncExecute = @Sendable (
        [String], @escaping @Sendable (String) -> Void
    ) async throws -> PermissionHostOneShotResult

    static func run(invocation: PermissionHostTrampolineInvocation, execute: Execute) -> Int32 {
        do {
            let transport = try Transport(invocation: invocation)
            defer { transport.close() }
            let result: PermissionHostOneShotResult
            do {
                result = try execute(invocation.commandArguments, transport.sink.emit)
            } catch {
                result = PermissionHostOneShotResult(error: error)
            }
            return try transport.finish(result)
        } catch {
            return transportFailure(error)
        }
    }

    static func run(invocation: PermissionHostTrampolineInvocation, execute: AsyncExecute) async -> Int32 {
        do {
            let transport = try Transport(invocation: invocation)
            defer { transport.close() }
            let result: PermissionHostOneShotResult
            do {
                result = try await execute(invocation.commandArguments, transport.sink.emit)
            } catch {
                result = PermissionHostOneShotResult(error: error)
            }
            return try transport.finish(result)
        } catch {
            return transportFailure(error)
        }
    }

    private struct Transport {
        let paths: [String: String]
        let handle: FileHandle?
        let sink: LineSink

        init(invocation: PermissionHostTrampolineInvocation) throws {
            paths = invocation.paths
            let pid = Data("\(getpid())\n".utf8)
            if let streamPath = paths[PermissionHostTrampolineFlag.stream] {
                try write(pid, to: paths[PermissionHostTrampolineFlag.pid])
                guard let stream = FileHandle(forWritingAtPath: streamPath) else {
                    throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: streamPath])
                }
                handle = stream
            } else {
                try? write(pid, to: paths[PermissionHostTrampolineFlag.pid])
                handle = nil
            }
            sink = LineSink(handle: handle)
        }

        func close() {
            try? handle?.close()
        }

        func finish(_ result: PermissionHostOneShotResult) throws -> Int32 {
            let stderrPath = paths[PermissionHostTrampolineFlag.stderr]
            let exitPath = paths[PermissionHostTrampolineFlag.exit]
            let status = Data("\(result.exitCode)\n".utf8)
            if let handle {
                try? handle.write(contentsOf: result.stdout)
                if let stderrPath {
                    try? write(result.stderr, to: stderrPath)
                } else {
                    FileHandle.standardError.write(result.stderr)
                }
                try? write(status, to: exitPath)
            } else {
                try write(sink.collected + result.stdout, to: paths[PermissionHostTrampolineFlag.stdout])
                try write(result.stderr, to: stderrPath)
                // Written last: its presence tells the caller the other two files are complete.
                try write(status, to: exitPath)
            }
            return result.exitCode
        }
    }

    private static func write(_ data: Data, to path: String?) throws {
        guard let path else { return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private static func transportFailure(_ error: any Error) -> Int32 {
        let message = "granny: Permission Host transport failed: \(error.localizedDescription)\n"
        FileHandle.standardError.write(Data(message.utf8))
        return GrannyExitCode.runtimeOrUncertainFailure.rawValue
    }

    /// Writes each line to the stream as it is emitted, or collects lines when there is no stream.
    private final class LineSink: @unchecked Sendable {
        private let lock = NSLock()
        private let handle: FileHandle?
        private var buffer = Data()

        init(handle: FileHandle?) {
            self.handle = handle
        }

        var collected: Data { lock.withLock { buffer } }

        func emit(_ line: String) {
            let data = Data((line + "\n").utf8)
            lock.withLock {
                if let handle {
                    try? handle.write(contentsOf: data)
                } else {
                    buffer.append(data)
                }
            }
        }
    }
}
