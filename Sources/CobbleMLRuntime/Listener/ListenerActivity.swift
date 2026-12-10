import Foundation
import Synchronization

/// What the listener is doing right now: requests in flight and when it last did real work. The idle exit
/// and health probes both read it.
final class ListenerActivity: Sendable {
    struct Snapshot {
        let uptime: Duration
        let idle: Duration
        let embeddingsIdle: Duration?
        let servedModelID: String?
        /// How long ago each audio model last served a request.
        let audioIdle: [String: Duration]
    }

    private struct State {
        var inFlight = 0
        var stopping = false
        var lastActivity: ContinuousClock.Instant
        var lastEmbeddings: ContinuousClock.Instant?
        var servedModelID: String?
        var lastAudioUse: [String: ContinuousClock.Instant] = [:]
    }

    private let startedAt = ContinuousClock.now
    private let state: Mutex<State>

    init() {
        state = Mutex(State(lastActivity: .now))
    }

    /// Atomically checks the shutdown gate and claims an in-flight slot before scheduling work.
    func tryBegin() -> Bool {
        state.withLock {
            guard !$0.stopping else { return false }
            $0.inFlight += 1
            return true
        }
    }

    func beginStopping() {
        state.withLock { $0.stopping = true }
    }

    var isStopping: Bool {
        state.withLock { $0.stopping }
    }

    func begin() {
        state.withLock { $0.inFlight += 1 }
    }

    /// A status probe leaves the idle clock alone, so checking on the listener never keeps it alive.
    func end(countsAsWork: Bool) {
        state.withLock {
            $0.inFlight -= 1
            if countsAsWork { $0.lastActivity = .now }
        }
    }

    func recordEmbeddings(modelID: String) {
        state.withLock {
            $0.lastEmbeddings = .now
            $0.servedModelID = modelID
        }
    }

    func recordAudio(modelID: String) {
        state.withLock { $0.lastAudioUse[modelID] = .now }
    }

    var inFlight: Int {
        state.withLock { $0.inFlight }
    }

    /// How long to wait before the idle timeout could next be reached, or `nil` when it has been.
    func timeUntilIdle(after timeout: Duration) -> Duration? {
        state.withLock {
            // While a request is in flight, recheck shortly so idle exit never waits almost twice `timeout`.
            guard $0.inFlight == 0 else { return min(timeout, .seconds(5)) }
            let remaining = timeout - (ContinuousClock.now - $0.lastActivity)
            return remaining > .zero ? remaining : nil
        }
    }

    func snapshot() -> Snapshot {
        let now = ContinuousClock.now
        return state.withLock {
            Snapshot(
                uptime: now - startedAt,
                idle: now - $0.lastActivity,
                embeddingsIdle: $0.lastEmbeddings.map { now - $0 },
                servedModelID: $0.servedModelID,
                audioIdle: $0.lastAudioUse.mapValues { now - $0 }
            )
        }
    }
}
