import Darwin
import Foundation
import SmithCore
import SmithMLContract
import Subprocess
import System

/// The one `cobble-ml score-photos --stream` child of a `cobble photos score` run. Each batch is one JSON
/// line down its stdin and one JSON line back, so SigLIP 2 loads once for the whole run. The child and
/// the batch directory in use are registered for signal cleanup, and `run` returns only once the child has
/// exited, whether the run finished, failed, or was cancelled.
final class PhotosScoreStreamChild: @unchecked Sendable {
    /// How long a finished run waits for the child to exit by itself after its stdin closes.
    static let completionGrace: Duration = .seconds(5)
    /// How long the child gets after SIGTERM before SIGKILL.
    static let terminateGrace: Duration = .seconds(2)

    private typealias Lines = SubprocessOutputSequence.StringSequence<UTF8>.AsyncIterator

    private let writer: StandardInputWriter
    private let terminate: @Sendable () async -> Void
    private let lock = NSLock()
    private var lines: Lines
    private var shutdownRequested = false
    private var activeDirectory: URL?

    private init(writer: StandardInputWriter, lines: Lines, terminate: @escaping @Sendable () async -> Void) {
        self.writer = writer
        self.lines = lines
        self.terminate = terminate
    }

    /// Starts the child, hands it to `body`, then closes its stdin and waits `completionGrace` for it to
    /// exit before SIGTERM and SIGKILL. When `body` throws, the child is terminated at once.
    static func run<Value: Sendable>(
        executableURL: URL, arguments: [String], body: (PhotosScoreStreamChild) async throws -> Value
    ) async throws -> Value {
        let teardown = [TeardownStep.gracefulShutDown(allowedDurationToNextStep: terminateGrace)]
        var options = PlatformOptions()
        options.teardownSequence = teardown
        let watchdog = LockBox<Task<Void, Never>?>(nil)
        let teardownFlag = LockBox(false)
        defer { watchdog.withLock { $0?.cancel() } }
        let finished = try await launchFailureTranslated(executableURL) {
            try await Subprocess.run(
                .path(FilePath(executableURL.path)), arguments: Arguments(arguments), platformOptions: options,
                input: .inputWriter, output: .sequence, error: .currentStandardError
            ) { execution -> Result<RunOutcome<Value>, any Error> in
                let pid = execution.processIdentifier.value
                let child = PhotosScoreStreamChild(
                    writer: execution.standardInputWriter,
                    lines: execution.standardOutput
                        .strings(separatedBy: .unicodeScalarSequence(["\n"]), bufferingPolicy: .unbounded)
                        .makeAsyncIterator(),
                    terminate: { await execution.teardown(using: teardown) }
                )
                // Both set after the launch so the child inherits neither ignored disposition. A child
                // that died early must fail the next write, not kill cobble with SIGPIPE.
                let previousPipeHandler = signal(SIGPIPE, SIG_IGN)
                let token = SmithSignalCleanup.register {
                    kill(pid, SIGKILL)
                    child.removeActiveDirectory()
                }
                defer { SmithSignalCleanup.unregister(token); signal(SIGPIPE, previousPipeHandler) }
                do {
                    let value = try await body(child)
                    let remaining = await child.closeAndDrain(watchdog: watchdog, teardownFlag: teardownFlag)
                    let failure = ChildFailure(stdout: Data(remaining.joined(separator: "\n").utf8))
                    return .success(RunOutcome(value: value, failure: failure))
                } catch {
                    teardownFlag.withLock { $0 = true }
                    await child.terminate()
                    return .failure(error)
                }
            }
        }
        watchdog.withLock { $0?.cancel() }
        return try Self.resolveFinished(
            finished.closureResult, status: finished.terminationStatus, teardownRequested: teardownFlag.withLock { $0 }
        )
    }

    private static func resolveFinished<Value: Sendable>(
        _ result: Result<RunOutcome<Value>, any Error>, status: TerminationStatus, teardownRequested: Bool
    ) throws -> Value {
        do {
            let outcome = try result.get()
            switch status {
            case .exited(0): return outcome.value
            case .exited: throw outcome.failure
            case .signaled(let sig) where teardownRequested && (sig == SIGTERM || sig == SIGKILL): return outcome.value
            default: throw outcome.failure
            }
        } catch let failure as ChildFailure {
            throw failure.reported(status: status)
        }
    }

    private struct RunOutcome<Value: Sendable>: Sendable {
        let value: Value
        let failure: ChildFailure
    }

    private final class LockBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    /// Names the batch directory a signal must remove; the batch runner removes it in every other case.
    func setActiveDirectory(_ directory: URL) {
        lock.withLock { activeDirectory = directory }
    }

    /// Sends one batch and returns its Label Scores, or throws what the child printed instead.
    func score(_ request: PhotosScoreRequest) async throws -> [PhotoLabelScoreItem] {
        let line = try JSONEncoder().encode(request) + Data("\n".utf8)
        let reply: String? = try await AsyncTimeout.withTimeout(
            after: .seconds(120),
            timeoutError: SmithError(code: "ml_runtime_timeout", message: "Timed out waiting for photo Label Scores.",
                                     exitCode: .runtimeOrUncertainFailure),
            onCancel: {},
            operation: {
                guard (try? await self.writer.write(Array(line))) != nil else { return nil }
                return await self.nextLine()
            }
        )
        if let reply, let decoded = try? JSONDecoder().decode(PhotosScoreBatchReply.self, from: Data(reply.utf8)) {
            return decoded.results
        }
        try Task.checkCancellation()
        let printed = ([reply].compactMap { $0 } + (await closeAndDrain())).joined(separator: "\n")
        throw ChildFailure(stdout: Data(printed.utf8))
    }

    private func nextLine() async -> String? {
        var iterator = lines
        defer { lines = iterator }
        return try? await iterator.next()
    }

    /// Closes the child's stdin and drains remaining stdout, arming a watchdog that stays alive until the
    /// enclosing `Subprocess.run` exits so a child that closes stdout without exiting is still terminated.
    private func closeAndDrain(
        watchdog: LockBox<Task<Void, Never>?>? = nil, teardownFlag: LockBox<Bool>? = nil
    ) async -> [String] {
        try? await writer.finish()
        let terminate = terminate
        let timer = Task {
            guard (try? await Task.sleep(for: Self.completionGrace)) != nil else { return }
            self.lock.withLock { self.shutdownRequested = true }
            teardownFlag?.withLock { $0 = true }
            await terminate()
        }
        if let watchdog {
            watchdog.withLock { $0 = timer }
        }
        var rest: [String] = []
        while let line = await nextLine() { rest.append(line) }
        if watchdog == nil { timer.cancel() }
        return rest
    }

    private func removeActiveDirectory() {
        if let directory = lock.withLock({ activeDirectory }) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func launchFailureTranslated<Value>(
        _ executableURL: URL, _ operation: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SmithError(
                code: "ml_runtime_failed",
                message: "cobble-ml at \(executableURL.path) could not run its scoring stream.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    /// What the child printed in place of a batch's Label Scores.
    private struct ChildFailure: Error {
        let stdout: Data

        /// The child's own typed error and exit code, exactly as a one-shot cobble-ml failure comes back.
        func reported(status: TerminationStatus) -> any Error {
            if case let .exited(code) = status, code != 0,
               SmithError.reported(stdout: stdout, exitCode: code) != nil {
                return PhotosScoreForwardedReply(
                    result: PermissionHostOneShotResult(exitCode: code, stdout: stdout, stderr: Data())
                )
            }
            return SmithError(
                code: "ml_runtime_failed",
                message: "cobble-ml stopped before returning Label Scores for a batch.",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }
}

/// A reply that is not a success, returned to the caller exactly as it came back.
struct PhotosScoreForwardedReply: Error {
    let result: PermissionHostOneShotResult
}
