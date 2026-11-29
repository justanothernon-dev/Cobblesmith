import Foundation
import GrannyCore

/// The condition protects admission and lifecycle only. The admitted operation owns the engine across awaits.
public final class MessagesWriteHostServer: @unchecked Sendable {
    public typealias CommandHandler = @Sendable (WriteHostWireRequest) async -> WriteHostWireResponse
    private typealias Completion = @Sendable (Error?) -> Void
    private let paths: WriteHostPaths
    private let runtime: any WriteHostRuntime
    private let primaryInstance: Bool
    private let idleTimeoutSeconds: Int?
    private let busyWaitMilliseconds: Int
    private let onDispose: @Sendable () async throws -> Void
    private let handler: CommandHandler
    private let gate = NSCondition()
    private var listener: WriteHostListener?
    private var active = false
    private var stopping = false
    private var stopped = false
    private var disposeError: Error?
    private var completions: [Completion] = []
    private let finished = DispatchGroup()
    private var idleTimer: DispatchSourceTimer?
    private var generation = 0

    public convenience init(
        paths: WriteHostPaths, runtime: any WriteHostRuntime, idleTimeoutSeconds: Int? = 7200,
        busyWaitMilliseconds: Int = 5000, onDispose: @escaping @Sendable () async -> Void,
        handler: @escaping CommandHandler
    ) {
        self.init(
            paths: paths, runtime: runtime, primaryInstance: false, idleTimeoutSeconds: idleTimeoutSeconds,
            busyWaitMilliseconds: busyWaitMilliseconds,
            onDisposeThrowing: { await onDispose() }, handler: handler
        )
    }

    public init(
        paths: WriteHostPaths, runtime: any WriteHostRuntime, primaryInstance: Bool = false,
        idleTimeoutSeconds: Int? = 7200, busyWaitMilliseconds: Int = 5000,
        onDisposeThrowing: @escaping @Sendable () async throws -> Void,
        handler: @escaping CommandHandler
    ) {
        (self.paths, self.runtime, self.primaryInstance) = (paths, runtime, primaryInstance)
        (self.idleTimeoutSeconds, self.busyWaitMilliseconds) = (idleTimeoutSeconds, busyWaitMilliseconds)
        (self.onDispose, self.handler) = (onDisposeThrowing, handler)
    }

    public func whenStopped(_ completion: @escaping @Sendable () -> Void) {
        finished.notify(queue: .main, execute: completion)
    }

    public func start() throws {
        try gate.withLock {
            guard listener == nil, !stopping else { throw POSIXError(.EALREADY) }
            let opened = try WriteHostListener(paths: paths) { [weak self] request, client in
                guard let self else {
                    close(client)
                    return
                }
                receive(request, client: client)
            }
            do {
                try paths.recoverState(runtime: runtime, primaryInstance: primaryInstance)
            } catch {
                opened.resume()
                opened.closeListener(removingState: false)
                throw error
            }
            finished.enter()
            listener = opened
            opened.resume()
            armIdleTimer()
        }
    }

    private func armIdleTimer() {
        guard let interval = idleTimeoutSeconds else { return }
        generation += 1
        let token = generation
        let timer = DispatchSource.makeTimerSource()
        timer.schedule(deadline: .now() + .seconds(max(0, interval)))
        timer.setEventHandler { [weak self] in self?.requestStop(idleGeneration: token) { _ in } }
        idleTimer = timer
        timer.resume()
    }

    private func receive(_ request: WriteHostWireRequest, client: Int32) {
        if request.action == "stop-host" {
            requestStop { error in
                if let error {
                    let failure = GrannyError(
                        code: "write_host_dispose_failed",
                        message: "Write host failed to clean up secondary Messages: \(error.localizedDescription)",
                        exitCode: .runtimeOrUncertainFailure,
                        retrySafe: true
                    )
                    WriteHostListener.reply(.init(error: failure), to: client)
                } else {
                    let result = WriteHostStopResult(stopped: true, wasRunning: true)
                    let json = (try? GrannyJSON.encodeToString(result, preservingFalseFor: ["wasRunning"])) ?? "{}"
                    WriteHostListener.reply(.init(exitCode: 0, stdout: json), to: client)
                }
            }
            return
        }
        let admitted = gate.withLock {
            let deadline = Date(timeIntervalSinceNow: Double(busyWaitMilliseconds) / 1000)
            while active && !stopping {
                if !gate.wait(until: deadline) { return false }
            }
            guard listener != nil, !stopping else { return false }
            active = true
            idleTimer?.cancel()
            idleTimer = nil
            return true
        }
        guard admitted else {
            let error = GrannyError(code: "write_busy", message: "Another write or shutdown is in progress.",
                                   exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Try again shortly.")
            WriteHostListener.reply(.init(error: error), to: client)
            return
        }
        Task {
            let response = await handler(request)
            WriteHostListener.reply(response, to: client)
            gate.withLock {
                active = false
                if stopping { dispose() } else { armIdleTimer() }
                gate.broadcast()
            }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in requestStop { _ in continuation.resume() } }
    }

    private func requestStop(idleGeneration: Int? = nil, completion: @escaping Completion) {
        gate.withLock {
            if let token = idleGeneration, token != generation || active { return }
            if stopped {
                completion(disposeError)
                return
            }
            completions.append(completion)
            guard !stopping else { return }
            stopping = true
            idleTimer?.cancel()
            gate.broadcast()
            if !active { dispose() }
        }
    }

    private func dispose() {
        Task {
            var caught: Error?
            do {
                try await onDispose()
            } catch {
                caught = error
            }
            gate.withLock {
                let started = listener != nil
                disposeError = caught
                // Preserve state file if disposal failed so the next host startup recovers any stale secondary PID.
                listener?.closeListener(removingState: caught == nil)
                listener = nil
                completions.forEach { $0(caught) }
                completions.removeAll()
                stopped = true
                if started { finished.leave() }
            }
        }
    }
}
