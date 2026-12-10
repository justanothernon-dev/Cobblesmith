import Foundation
import SmithCore
import Synchronization
import Testing

@Suite("SmithCore AsyncTimeout Acceptance (S-03)")
struct MapsSlice1AsyncTimeoutAcceptanceTests {
    @Test("S-03: AsyncTimeout returns value on timely completion without calling onCancel")
    func returnsValueWithoutCallingOnCancel() async throws {
        let cancelled = Mutex(false)
        let timeoutError = SmithError(
            code: "maps_timeout",
            message: "Timed out.",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
        let value: String = try await AsyncTimeout.withTimeout(
            after: .seconds(2),
            timeoutError: timeoutError,
            onCancel: { cancelled.withLock { $0 = true } },
            operation: { "ok" }
        )
        #expect(value == "ok")
        #expect(!cancelled.withLock { $0 })
    }

    @Test("S-03: AsyncTimeout throws timeoutError and invokes onCancel when operation exceeds deadline")
    func invokesOnCancelAndThrowsTimeoutError() async {
        let cancelled = Mutex(false)
        let timeoutError = SmithError(
            code: "maps_timeout",
            message: "Apple Maps request timed out.",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
        await #expect {
            let _: String = try await AsyncTimeout.withTimeout(
                after: .milliseconds(40),
                timeoutError: timeoutError,
                onCancel: { cancelled.withLock { $0 = true } },
                operation: {
                    try await Task.sleep(for: .seconds(5))
                    return "too-late"
                }
            )
        } throws: { error in
            let smith = error as? SmithError
            return smith?.code == "maps_timeout"
                && smith?.exitCode == .runtimeOrUncertainFailure
                && smith?.retrySafe == true
        }
        #expect(cancelled.withLock { $0 })
    }

    @Test("AsyncTimeout does not start work when the calling task is already cancelled")
    func asyncTimeoutSkipsWorkWhenPreCancelled() async {
        let timeoutError = SmithError(code: "maps_timeout", message: "Timed out.", exitCode: .runtimeOrUncertainFailure)
        let started = Mutex(0)
        let task = Task<Void, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                let _: Int = try await AsyncTimeout.withTimeout(after: .seconds(5), timeoutError: timeoutError) { _ in
                    started.withLock { $0 += 1 }
                    return { started.withLock { $0 += 10 } }
                }
                Issue.record("Expected CancellationError from callback overload")
            } catch is CancellationError {
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            do {
                let _: Int = try await AsyncTimeout.withTimeout(
                    after: .seconds(5), timeoutError: timeoutError,
                    onCancel: { started.withLock { $0 += 100 } },
                    operation: {
                        started.withLock { $0 += 1000 }
                        return 1
                    }
                )
                Issue.record("Expected CancellationError from async overload")
            } catch is CancellationError {
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        await task.value
        #expect(started.withLock { $0 } == 0)
    }
}
