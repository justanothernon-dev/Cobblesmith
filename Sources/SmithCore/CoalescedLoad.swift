import Foundation

/// Coalesces concurrent waiters onto one task; cancels the underlying load only when all waiters cancel.
public actor CoalescedLoad<Value: Sendable> {
    private var task: Task<Void, Never>?
    private var outcome: Result<Value, Error>?
    private var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    private let operation: @Sendable () async throws -> Value

    public init(operation: @escaping @Sendable () async throws -> Value) {
        self.operation = operation
    }

    public var isFinished: Bool { outcome != nil }
    public var waiterCount: Int { waiters.count }

    public func value() async throws -> Value {
        try Task.checkCancellation()
        if let outcome { return try outcome.get() }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if let outcome {
                    continuation.resume(with: outcome)
                    return
                }
                waiters[id] = continuation
                if task == nil {
                    let work = operation
                    task = Task {
                        let result: Result<Value, Error>
                        do { result = .success(try await work()) } catch { result = .failure(error) }
                        self.finish(result)
                    }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }

    private func cancelWaiter(id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
        if waiters.isEmpty, outcome == nil {
            task?.cancel()
            task = nil
            outcome = .failure(CancellationError())
        }
    }

    private func finish(_ result: Result<Value, Error>) {
        guard outcome == nil else { return }
        outcome = result
        let pending = waiters
        waiters = [:]
        for continuation in pending.values { continuation.resume(with: result) }
    }
}

/// Runs work one turn at a time in FIFO order; a caller cancelled while queued leaves the queue immediately.
public actor SerialExecutionLane {
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    public init() {}

    public func run<Output: Sendable>(_ operation: @Sendable () async throws -> Output) async throws -> Output {
        try await acquire()
        defer { release() }
        return try await operation()
    }

    public func acquire() async throws {
        try Task.checkCancellation()
        guard busy else {
            busy = true
            return
        }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if busy {
                    waiters.append((waiterID, continuation))
                } else {
                    busy = true
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { await self.cancel(waiterID) }
        }
    }

    public func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ waiterID: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
