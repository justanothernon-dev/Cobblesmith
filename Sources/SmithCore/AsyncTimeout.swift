// Adapted from remindctl (https://github.com/openclaw/remindctl), MIT License.
// Copyright (c) 2026 Peter Steinberger
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import Foundation

/// Bridges a callback API into `async` with a hard deadline; the first of result, timeout, or cancellation wins.
public enum AsyncTimeout {
    public typealias Cancellation = @Sendable () -> Void

    public final class Completion<Value: Sendable>: @unchecked Sendable {
        private let state: AsyncTimeoutState<Value>

        fileprivate init(state: AsyncTimeoutState<Value>) {
            self.state = state
        }

        public func resume(with result: Result<Value, any Error>) {
            guard state.claim() else { return }
            state.finish(with: result)
        }

        public func resume(returning value: Value) {
            resume(with: .success(value))
        }

        fileprivate var isFinished: Bool {
            state.isFinished
        }

        public func resume(throwing error: any Error) {
            resume(with: .failure(error))
        }
    }

    public static func withTimeout<Value: Sendable>(
        after duration: Duration,
        timeoutError: SmithError,
        onCancel: @escaping @Sendable () -> Void,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        return try await withTimeout(after: duration, timeoutError: timeoutError) { completion in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    guard !completion.isFinished else { throw CancellationError() }
                    completion.resume(returning: try await operation())
                } catch {
                    completion.resume(throwing: error)
                }
            }
            return {
                task.cancel()
                onCancel()
            }
        }
    }

    public static func withTimeout<Value: Sendable>(
        after duration: Duration,
        timeoutError: SmithError,
        start: @Sendable (Completion<Value>) -> Cancellation?
    ) async throws -> Value {
        try Task.checkCancellation()
        let state = AsyncTimeoutState<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.install(continuation) else { return }
                state.installCancellation(start(Completion(state: state)))
                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: duration)
                    } catch {
                        return
                    }
                    state.abort(with: .failure(timeoutError))
                }
                state.installTimeoutTask(timeoutTask)
            }
        } onCancel: {
            state.abort(with: .failure(CancellationError()))
        }
    }
}

private final class AsyncTimeoutState<Value: Sendable>: @unchecked Sendable {
    private enum Phase {
        case waiting
        case claimed
        case finished
    }

    private struct Abort {
        let continuation: CheckedContinuation<Value, any Error>?
        let cancellation: AsyncTimeout.Cancellation?
        let timeoutTask: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var phase = Phase.waiting
    private var continuation: CheckedContinuation<Value, any Error>?
    private var pendingResult: Result<Value, any Error>?
    private var timeoutTask: Task<Void, Never>?
    private var cancellation: AsyncTimeout.Cancellation?
    private var shouldCancelOperation = false

    var isFinished: Bool {
        lock.withLock { phase == .finished }
    }

    func install(_ continuation: CheckedContinuation<Value, any Error>) -> Bool {
        let pending = lock.withLock { () -> Result<Value, any Error>? in
            guard let pendingResult else {
                self.continuation = continuation
                return nil
            }
            self.pendingResult = nil
            return pendingResult
        }
        if let pending {
            continuation.resume(with: pending)
            return false
        }
        return true
    }

    func installCancellation(_ cancellation: AsyncTimeout.Cancellation?) {
        let cancellationToRun = lock.withLock { () -> AsyncTimeout.Cancellation? in
            guard phase != .finished else { return shouldCancelOperation ? cancellation : nil }
            self.cancellation = cancellation
            return nil
        }
        cancellationToRun?()
    }

    func installTimeoutTask(_ timeoutTask: Task<Void, Never>) {
        let shouldCancel = lock.withLock { () -> Bool in
            guard phase == .waiting else { return true }
            self.timeoutTask = timeoutTask
            return false
        }
        if shouldCancel { timeoutTask.cancel() }
    }

    func claim() -> Bool {
        let pendingTimeout = lock.withLock { () -> Task<Void, Never>?? in
            guard phase == .waiting else { return .none }
            phase = .claimed
            let pending = timeoutTask
            timeoutTask = nil
            return .some(pending)
        }
        guard let pendingTimeout else { return false }
        pendingTimeout?.cancel()
        return true
    }

    func finish(with result: Result<Value, any Error>) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, any Error>? in
            guard phase == .claimed else { return nil }
            phase = .finished
            cancellation = nil
            guard let continuation else {
                pendingResult = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        waiting?.resume(with: result)
    }

    func abort(with result: Result<Value, any Error>) {
        let outcome = lock.withLock { () -> Abort? in
            guard phase == .waiting else { return nil }
            phase = .finished
            shouldCancelOperation = true
            let waiting = continuation
            continuation = nil
            if waiting == nil { pendingResult = result }
            let outcome = Abort(continuation: waiting, cancellation: cancellation, timeoutTask: timeoutTask)
            cancellation = nil
            timeoutTask = nil
            return outcome
        }
        guard let outcome else { return }
        outcome.timeoutTask?.cancel()
        outcome.cancellation?()
        outcome.continuation?.resume(with: result)
    }
}
