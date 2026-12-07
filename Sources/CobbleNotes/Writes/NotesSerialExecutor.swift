import Dispatch
import Synchronization

/// Each new task waits for its predecessor's entire dispatch and readback. Cancellation of an
/// individual caller never cancels the independently owned task.
public final class NotesSerialExecutor: Sendable {
    private let queue = DispatchSerialQueue(label: "CobbleNotes.writes")
    private let tail = Mutex<Task<Void, Never>?>(nil)

    public init() {}

    public func runUncancelled<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let next = tail.withLock { previous in
            let predecessor = previous
            let next = Task(executorPreference: queue) {
                await predecessor?.value
                return try await operation()
            }
            previous = Task { _ = await next.result }
            return next
        }
        return try await next.value
    }
}
