import Darwin
import Foundation

/// The serial queue orders admission, config snapshots and lifecycle changes. Socket I/O and handlers run elsewhere.
public final class PermissionHostServer: @unchecked Sendable {
    public typealias OneShotHandler = @Sendable (PermissionHostWireRequest, PermissionHostRequestContext)
        async throws -> PermissionHostWireResponse
    public typealias StreamHandler = @Sendable (PermissionHostWireRequest, PermissionHostRequestContext,
                                                @escaping @Sendable (String) -> Void) async throws -> Int32
    fileprivate typealias StopCompletion = @Sendable (PermissionHostFrame) -> Void

    private struct Work: Sendable {
        let request: PermissionHostWireRequest
        let context: PermissionHostRequestContext
        let peer: PermissionHostSocket
    }

    /// One Apple app domain's Write Lane: at most one active writer plus its FIFO queue of waiting writers.
    private struct DomainWriteLaneState {
        var waiting: [Work] = []
    }

    private enum Phase { case cold, serving, draining, disposing, stopped }
    private let queue = DispatchQueue(label: "cobble.permission-host.lifecycle")
    private let finished = DispatchGroup()
    private let paths: PermissionHostPaths
    private let buildCommit: String
    private let instance = UUID()
    private let busyWaitMilliseconds: Int
    private let registry: DomainRegistry
    private let stopDrainMilliseconds: Int
    private let onConfigReload: @Sendable (SmithConfig) -> Void
    private let onDispose: @Sendable () async throws -> Void
    private let hasActiveBackgroundWork: @Sendable () -> Bool
    private let oneShotHandler: OneShotHandler
    private let streamHandler: StreamHandler?
    private let peerVerifier: any PeerCodeVerifier
    private var cache: PermissionHostConfigCache
    private var listener: PermissionHostListener?
    private var phase = Phase.cold
    private var idleTimer: DispatchWorkItem?
    private var generation = 0
    private var active = 0
    private var inFlightHandshakes = 0
    private var idlePendingAfterHandshake = false
    // A domain has an entry exactly while one of its writers is active.
    private var writeLanes: [String: DomainWriteLaneState] = [:]
    private var streams: [Int32: PermissionHostStream] = [:]
    private var stopCompletions: [UUID: StopCompletion] = [:]
    private var handshakes: [Int32: PermissionHostSocket] = [:]

    public init(paths: PermissionHostPaths = .default(), configURL: URL? = nil,
                registry: DomainRegistry = .shared, buildCommit: String = SmithCore.buildCommit,
                busyWaitMilliseconds: Int = 5000,
                stopDrainMilliseconds: Int = 15_000,
                peerVerifier: any PeerCodeVerifier = LivePeerCodeVerifier(),
                onDispose: @escaping @Sendable () async throws -> Void = {},
                onConfigReload: @escaping @Sendable (SmithConfig) -> Void = { _ in },
                hasActiveBackgroundWork: @escaping @Sendable () -> Bool = { false },
                oneShotHandler: @escaping OneShotHandler, streamHandler: StreamHandler? = nil) {
        self.paths = paths
        self.buildCommit = buildCommit
        self.busyWaitMilliseconds = max(0, busyWaitMilliseconds)
        self.registry = registry
        self.stopDrainMilliseconds = max(0, stopDrainMilliseconds)
        self.onConfigReload = onConfigReload
        self.onDispose = onDispose
        self.hasActiveBackgroundWork = hasActiveBackgroundWork
        self.oneShotHandler = oneShotHandler
        self.streamHandler = streamHandler
        self.peerVerifier = peerVerifier
        let defaultURL = paths.homeURL.map { SmithConfigLoader.defaultURL(environment: ["HOME": $0.path]) }
        cache = .init(url: configURL ?? defaultURL ?? SmithConfigLoader.defaultURL)
    }

    public func start() throws {
        try queue.sync {
            guard phase == .cold else { throw POSIXError(.EALREADY) }
            guard let start = PermissionHostStateRecord.startTime(getpid()) else { throw POSIXError(.ESRCH) }
            let record = PermissionHostStateRecord(hostPid: getpid(), hostStartTime: start,
                                                   buildCommit: buildCommit, instance: instance)
            listener = try PermissionHostListener(paths: paths, record: record, peerVerifier: peerVerifier) { peer in
                self.queue.async { self.readRequest(peer) }
            }
            phase = .serving
            finished.enter()
            // Invalid initial config belongs to the first request. Keep listening so an edit can repair it.
            try? refreshConfig()
            // A cold launch with zero idle time must still serve the request that caused the launch.
            if cache.config.resolvedHostIdleSeconds != 0 { armIdle() }
        }
    }

    public func waitUntilStopped() async {
        await withCheckedContinuation { continuation in
            finished.notify(queue: .global()) { continuation.resume() }
        }
    }

    public func stop() async {
        await withCheckedContinuation { continuation in
            queue.async { self.drain(milliseconds: self.stopDrainMilliseconds) { _ in continuation.resume() } }
        }
    }

    private func refreshConfig() throws {
        if try cache.refresh() { onConfigReload(cache.config) }
    }

    private func readRequest(_ peer: PermissionHostSocket) {
        guard phase == .serving || phase == .draining else {
            peer.disconnect()
            return
        }
        handshakes[peer.descriptor] = peer
        inFlightHandshakes += 1
        DispatchQueue.global().async {
            let request = try? peer.receive(PermissionHostWireRequest.self)
            self.queue.async {
                self.handshakes[peer.descriptor] = nil
                self.inFlightHandshakes -= 1
                if let request {
                    self.receive(request, peer: peer)
                }
                self.finishHandshakeIdleOrDrainCheck()
            }
        }
    }

    private func receive(_ request: PermissionHostWireRequest, peer: PermissionHostSocket) {
        if request.kind == .stopHost {
            if let target = request.expectedInstance {
                if target != instance {
                    reply(.stopped(.init(stopped: false, wasRunning: true)), to: peer)
                    return
                }
            } else if request.buildCommit != buildCommit {
                reply(.mismatch(instance), to: peer)
                return
            }
            // Keep the CLI process alive through delivery of its final stop response.
            finished.enter()
            let window = max(0, request.drainMilliseconds ?? stopDrainMilliseconds)
            drain(milliseconds: min(stopDrainMilliseconds, window)) { frame in
                self.reply(frame, to: peer) { self.finished.leave() }
            }
            return
        }
        guard request.buildCommit == buildCommit else { return reply(.mismatch(instance), to: peer) }
        guard phase == .serving else { return reply(.failure(SmithError.permissionHostBusy), to: peer) }
        beginWork()
        do {
            try refreshConfig()
            let context = PermissionHostRequestContext(
                callerCwd: request.callerCwd,
                callerInteractiveTTY: request.callerInteractiveTTY,
                config: cache.config
            )
            let work = Work(request: request, context: context, peer: peer)
            if request.kind == .streaming {
                try startStream(work)
            } else if let domain = request.lane.writeDomain, writeLanes[domain] != nil {
                enqueue(work, domain: domain)
            } else {
                execute(work)
            }
        } catch {
            finish(.failure(error), peer: peer)
        }
    }

    private func beginWork() {
        active += 1
        generation += 1
        idlePendingAfterHandshake = false
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func enqueue(_ work: Work, domain: String) {
        writeLanes[domain]?.waiting.append(work)
        // A domain whose writes outlast the default wait declares its own Write Lane budget.
        let waitMs = registry.descriptor(for: domain)?.writeLaneWaitMilliseconds
            ?? registry.allDescriptors().first(where: { $0.writeLane == domain })?.writeLaneWaitMilliseconds
            ?? busyWaitMilliseconds
        queue.asyncAfter(deadline: .now() + .milliseconds(waitMs)) { [weak self, weak peer = work.peer] in
            guard let self, let peer,
                  let index = writeLanes[domain]?.waiting.firstIndex(where: { $0.peer === peer })
            else { return }
            writeLanes[domain]?.waiting.remove(at: index)
            finish(.failure(SmithError.permissionHostBusy), peer: peer)
        }
    }

    private func execute(_ work: Work) {
        let writeDomain = work.request.lane.writeDomain
        if let writeDomain, writeLanes[writeDomain] == nil { writeLanes[writeDomain] = DomainWriteLaneState() }
        let peer = work.peer
        let monitor = DispatchSource.makeReadSource(fileDescriptor: peer.descriptor, queue: .global())
        let task = Task {
            defer { monitor.cancel() }
            let frame: PermissionHostFrame
            do {
                let result = try await oneShotHandler(work.request, work.context)
                if Task.isCancelled {
                    result.onDeliveryFailure?()
                    frame = .failure(CancellationError())
                } else {
                    frame = .result(result)
                }
            } catch {
                frame = .failure(error)
            }
            finish(frame, peer: peer, releasingLane: writeDomain)
        }
        // Cancel in-flight one-shot work (such as multi-target batches) if the caller disconnects early.
        monitor.setEventHandler {
            var peek: UInt8 = 0
            let count = recv(peer.descriptor, &peek, 1, MSG_PEEK | MSG_DONTWAIT)
            if count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                monitor.cancel()
                task.cancel()
            }
        }
        monitor.resume()
    }

    private func finish(_ frame: PermissionHostFrame, peer: PermissionHostSocket, releasingLane: String? = nil) {
        // Release the Write Lane immediately once the handler finishes so a slow socket reader cannot stall writers.
        if let domain = releasingLane {
            queue.async {
                // The lane stays held while it hands over to its next waiting writer in arrival order.
                if self.writeLanes[domain]?.waiting.isEmpty == false,
                   let next = self.writeLanes[domain]?.waiting.removeFirst() {
                    self.execute(next)
                } else {
                    self.writeLanes[domain] = nil
                }
            }
        }
        reply(frame, to: peer) {
            self.queue.async {
                self.endWork()
            }
        }
    }

    private func startStream(_ work: Work) throws {
        guard work.request.lane == .concurrent, let streamHandler else {
            throw SmithError(code: "unsupported_stream", message: "No handler for this stream.", exitCode: .usageError)
        }
        let stream = PermissionHostStream(peer: work.peer, request: work.request, context: work.context,
                                          handler: streamHandler)
        let descriptor = work.peer.descriptor
        streams[descriptor] = stream
        Task {
            await stream.finish()
            queue.async {
                self.streams[descriptor] = nil
                self.endWork()
            }
        }
    }
}

private extension PermissionHostServer {
    func finishHandshakeIdleOrDrainCheck() {
        guard active == 0, inFlightHandshakes == 0 else { return }
        if phase == .draining {
            dispose()
        } else if phase == .serving, idlePendingAfterHandshake {
            idlePendingAfterHandshake = false
            if hasActiveBackgroundWork() { armIdle() } else { dispose() }
        }
    }

    func reply(_ frame: PermissionHostFrame, to peer: PermissionHostSocket,
               then: @escaping @Sendable () -> Void = {}) {
        DispatchQueue.global().async {
            do {
                try peer.send(frame)
            } catch let error as POSIXError where error.code == .EMSGSIZE {
                if case let .result(result) = frame {
                    result.onDeliveryFailure?()
                }
                if case .failure = frame {
                    // Already a failure frame; avoid recursive error replies.
                } else {
                    let oversized = PermissionHostFrame.failure(
                        SmithError.permissionHostFrameTooLarge(direction: "Response")
                    )
                    try? peer.send(oversized)
                }
            } catch {
                if case let .result(result) = frame {
                    result.onDeliveryFailure?()
                }
            }
            then()
        }
    }
    func endWork() {
        active -= 1
        guard active == 0 else { return }
        if phase == .draining {
            if inFlightHandshakes == 0 { dispose() }
        } else {
            idlePendingAfterHandshake = false
            armIdle()
        }
    }

    func armIdle() {
        guard phase == .serving, let seconds = cache.config.resolvedHostIdleSeconds else { return }
        if seconds <= 0, !hasActiveBackgroundWork(), inFlightHandshakes == 0 { return dispose() }
        let token = generation
        let timer = DispatchWorkItem { [weak self] in
            guard let self, phase == .serving, active == 0, generation == token else { return }
            if inFlightHandshakes > 0 {
                idlePendingAfterHandshake = true
                idleTimer = nil
                return
            }
            // Warm background work (such as a Replay Buffer) restarts the idle wait instead of ending the host.
            if hasActiveBackgroundWork() { armIdle() } else { dispose() }
        }
        idleTimer = timer
        // A zero idle timeout still rechecks background work, so the host exits soon after that work ends.
        queue.asyncAfter(deadline: .now() + max(Double(seconds), 0.25), execute: timer)
    }

    func drain(milliseconds: Int, completion: @escaping StopCompletion) {
        guard phase != .cold, phase != .stopped else {
            completion(.stopped(.init(stopped: true, wasRunning: false)))
            return
        }
        let token = UUID()
        stopCompletions[token] = completion
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            self?.stopCompletions.removeValue(forKey: token)?(.failure(SmithError.permissionHostBusy))
        }
        guard phase == .serving else { return }
        phase = .draining
        idlePendingAfterHandshake = false
        idleTimer?.cancel()
        idleTimer = nil
        // Queued writers in every lane are refused; active writers hold `active` until they finish.
        for domain in writeLanes.keys {
            for work in writeLanes[domain]?.waiting ?? [] {
                finish(.failure(SmithError.permissionHostBusy), peer: work.peer)
            }
            writeLanes[domain]?.waiting.removeAll()
        }
        for stream in streams.values { stream.cancel() }
        if active == 0, inFlightHandshakes == 0 { dispose() }
    }

    func dispose() {
        phase = .disposing
        Task {
            let result: PermissionHostFrame
            let removeState: Bool
            do {
                try await onDispose()
                result = .stopped(.init(stopped: true, wasRunning: true))
                removeState = true
            } catch {
                result = .failure(error)
                removeState = false
            }
            queue.async {
                for peer in self.handshakes.values { peer.disconnect() }
                self.listener?.close(removingState: removeState)
                self.listener = nil
                self.phase = .stopped
                for completion in self.stopCompletions.values { completion(result) }
                self.stopCompletions.removeAll()
                self.finished.leave()
            }
        }
    }
}
