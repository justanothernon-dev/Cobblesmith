import Foundation
import SmithCore
import Subprocess
import System

/// Live `swift-subprocess` adapter implementing deadline-bounded child process execution.
public struct LiveSubprocessRunner: SubprocessRunner {
    /// Generous capture limit so large outputs (for example `mdfind` paths) never truncate or stall pipes.
    public static let outputLimit = 16 * 1024 * 1024

    public init() {}

    public func run(_ invocation: SubprocessInvocation) async throws -> SubprocessResult {
        let path = invocation.executablePath
        let outcome = try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask { try await Outcome.finished(execute(invocation)) }
            group.addTask {
                try await Task.sleep(for: invocation.timeout)
                return .timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else {
                throw SubprocessFailure.launchFailed(executablePath: path, message: "No result.")
            }
            return first
        }
        switch outcome {
        case .timedOut:
            throw SubprocessFailure.timedOut(executablePath: path, timeout: invocation.timeout)
        case let .finished(result):
            return result
        }
    }

    private enum Outcome: Sendable {
        case finished(SubprocessResult)
        case timedOut
    }

    private func execute(_ invocation: SubprocessInvocation) async throws -> SubprocessResult {
        var environment = Environment.inherit
        if let overrides = invocation.environment {
            var keyed: [Environment.Key: String?] = [:]
            for (key, value) in overrides { keyed[Environment.Key(stringLiteral: key)] = value }
            environment = environment.updating(keyed)
        }
        let execution: ExecutionResult<Void, BytesOutput, BytesOutput>
        do {
            if let stdinData = invocation.stdinData {
                execution = try await Subprocess.run(
                    .path(FilePath(invocation.executablePath)),
                    arguments: Arguments(invocation.arguments),
                    environment: environment,
                    input: .data(stdinData),
                    output: .bytes(limit: Self.outputLimit),
                    error: .bytes(limit: Self.outputLimit)
                )
            } else {
                execution = try await Subprocess.run(
                    .path(FilePath(invocation.executablePath)),
                    arguments: Arguments(invocation.arguments),
                    environment: environment,
                    output: .bytes(limit: Self.outputLimit),
                    error: .bytes(limit: Self.outputLimit)
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SubprocessFailure.launchFailed(executablePath: invocation.executablePath, message: "\(error)")
        }
        switch execution.terminationStatus {
        case let .exited(code):
            return SubprocessResult(
                exitCode: code,
                stdout: Data(execution.standardOutput),
                stderr: Data(execution.standardError)
            )
        case let .signaled(signal):
            throw SubprocessFailure.signaled(executablePath: invocation.executablePath, signal: signal)
        }
    }
}
