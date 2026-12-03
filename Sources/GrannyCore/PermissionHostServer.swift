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

    private enum Phase { case cold, serving, draining, disposing, stopped }
    private let queue = DispatchQueue(label: "granny.permission-host.lifecycle")
    private let finished = DispatchGroup()
    private let paths: PermissionHostPaths
    private let buildCommit: String
    private let instance = UUID()
    private let busyWaitMilliseconds: Int
    private let stopDrainMilliseconds: Int
    private let onConfigReload: @Sendable (GrannyConfig) -> Void
    private let onStart: @Sendable () -> Void
    private let onDispose: @Sendable () async throws -> Void
    private let oneShotHandler: OneShotHandler
    private let streamHandler: StreamHandler?
    private var cache: PermissionHostConfigCache
    private var listener: PermissionHostListener?
    private var phase = Phase.cold
    private var idleTimer: DispatchWorkItem?
    private var generation = 0
    private var active = 0
    private var writing = false
    private var waiting: [Work] = []
    private var streams: [Int32: PermissionHostStream] = [:]
    private var stopCompletions: [UUID: StopCompletion] = [:]
    private var handshakes: [Int32: PermissionHostSocket] = [:]

    public init(paths: PermissionHostPaths = .default(), configURL: URL? = nil,
                buildCommit: String = GrannyCore.buildCommit, busyWaitMilliseconds: Int = 5000,
                stopDrainMilliseconds: Int = 15_000,
                onStart: @escaping @Sendable () -> Void = {},
                onDispose: @escaping @Sendable () async throws -> Void = {},
                onConfigReload: @escaping @Sendable (GrannyConfig) -> Void = { _ in },
                oneShotHandler: @escaping OneShotHandler, streamHandler: StreamHandler? = nil) {
        self.paths = paths
        self.buildCommit = buildCommit
        self.busyWaitMilliseconds = max(0, busyWaitMilliseconds)
        self.stopDrainMilliseconds = max(0, stopDrainMilliseconds)
        self.onConfigReload = onConfigReload
        self.onStart = onStart
        self.onDispose = onDispose
        self.oneShotHandler = oneShotHandler
        self.streamHandler = streamHandler
        let defaultURL = paths.homeURL.map { GrannyConfigLoader.defaultURL(environment: ["HOME": $0.path]) }
        cache = .init(url: configURL ?? defaultURL ?? GrannyConfigLoader.defaultURL)
    }

    public func start() throws {
        try queue.sync {
            guard phase == .cold else { throw POSIXError(.EALREADY) }
            guard let start = PermissionHostStateRecord.startTime(getpid()) else { throw POSIXError(.ESRCH) }
            let record = PermissionHostStateRecord(hostPid: getpid(), hostStartTime: start,
                                                   buildCommit: buildCommit, instance: instance)
            listener = try PermissionHostListener(paths: paths, record: record) { peer in
                self.queue.async { self.readRequest(peer) }
            }
            onStart()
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
        guard phase != .stopped else { return }
        handshakes[peer.descriptor] = peer
        DispatchQueue.global().async {
            let request = try? peer.receive(PermissionHostWireRequest.self)
            self.queue.async {
                self.handshakes[peer.descriptor] = nil
                if let request { self.receive(request, peer: peer) }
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
        guard phase == .serving else { return reply(.failure(GrannyError.permissionHostBusy), to: peer) }
        beginWork()
        do {
            try refreshConfig()
            let context = PermissionHostRequestContext(callerCwd: request.callerCwd,
                                                       callerInteractiveTTY: request.callerInteractiveTTY,
                                                       config: cache.config)
            let work = Work(request: request, context: context, peer: peer)
            if request.kind == .streaming {
                try startStream(work)
            } else if request.lane == .serializedWrite && writing {
                enqueue(work)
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
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func enqueue(_ work: Work) {
        waiting.append(work)
        queue.asyncAfter(deadline: .now() + .milliseconds(busyWaitMilliseconds)) { [weak self, weak peer = work.peer] in
            guard let self, let peer,
                  let index = waiting.firstIndex(where: { $0.peer === peer })
            else { return }
            waiting.remove(at: index)
            finish(.failure(GrannyError.permissionHostBusy), peer: peer)
        }
    }

    private func execute(_ work: Work) {
        let isWrite = work.request.lane == .serializedWrite
        if isWrite { writing = true }
        let peer = work.peer
        let monitor = DispatchSource.makeReadSource(fileDescriptor: peer.descriptor, queue: .global())
        let task = Task {
            defer { monitor.cancel() }
            let frame: PermissionHostFrame
            do {
                frame = .result(try await oneShotHandler(work.request, work.context))
            } catch {
                frame = .failure(error)
            }
            finish(frame, peer: peer, releaseWrite: isWrite)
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

    private func finish(_ frame: PermissionHostFrame, peer: PermissionHostSocket, releaseWrite: Bool = false) {
        // Release the write lane immediately once the handler finishes so a slow socket reader cannot stall writers.
        if releaseWrite {
            queue.async {
                self.writing = false
                if !self.waiting.isEmpty { self.execute(self.waiting.removeFirst()) }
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
            throw GrannyError(code: "unsupported_stream", message: "No handler for this stream.", exitCode: .usageError)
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

    private func reply(_ frame: PermissionHostFrame, to peer: PermissionHostSocket,
                       then: @escaping @Sendable () -> Void = {}) {
        DispatchQueue.global().async {
            try? peer.send(frame)
            then()
        }
    }
}

private extension PermissionHostServer {
    func endWork() {
        active -= 1
        guard active == 0 else { return }
        if phase == .draining { dispose() } else { armIdle() }
    }

    func armIdle() {
        guard phase == .serving, let seconds = cache.config.resolvedHostIdleSeconds else { return }
        guard seconds > 0 else { return dispose() }
        let token = generation
        let timer = DispatchWorkItem { [weak self] in
            guard let self, phase == .serving, active == 0, generation == token else { return }
            dispose()
        }
        idleTimer = timer
        queue.asyncAfter(deadline: .now() + Double(seconds), execute: timer)
    }

    func drain(milliseconds: Int, completion: @escaping StopCompletion) {
        guard phase != .cold, phase != .stopped else {
            completion(.stopped(.init(stopped: true, wasRunning: false)))
            return
        }
        let token = UUID()
        stopCompletions[token] = completion
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            self?.stopCompletions.removeValue(forKey: token)?(.failure(GrannyError.permissionHostBusy))
        }
        guard phase == .serving else { return }
        phase = .draining
        idleTimer?.cancel()
        for work in waiting { finish(.failure(GrannyError.permissionHostBusy), peer: work.peer) }
        waiting.removeAll()
        for stream in streams.values { stream.cancel() }
        if active == 0 { dispose() }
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
