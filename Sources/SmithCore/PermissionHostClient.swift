import Darwin
import Foundation

public struct PermissionHostClient: Sendable {
    public typealias Spawner = @Sendable (PermissionHostPaths) throws -> Void

    private let paths: PermissionHostPaths
    private let buildCommit: String
    private let stopDrainMilliseconds: Int
    private let spawner: Spawner?
    private let peerVerifier: any PeerCodeVerifier
    private let launchTimeout: Duration
    private let appLauncher: LivePermissionHostLauncher.AppLauncher?
    private let appBundleURLOverride: URL?

    public init(paths: PermissionHostPaths = .default(), buildCommit: String = SmithCore.buildCommit,
                stopDrainMilliseconds: Int = 15_000,
                peerVerifier: any PeerCodeVerifier = LivePeerCodeVerifier(), spawner: Spawner? = nil) {
        self.init(paths: paths, buildCommit: buildCommit, stopDrainMilliseconds: stopDrainMilliseconds,
                  spawner: spawner, launchTimeout: .seconds(10), appLauncher: nil, appBundleURLOverride: nil,
                  peerVerifier: peerVerifier)
    }

    package init(paths: PermissionHostPaths = .default(), buildCommit: String = SmithCore.buildCommit,
                 stopDrainMilliseconds: Int = 15_000, spawner: Spawner? = nil,
                 launchTimeout: Duration = .seconds(10),
                 appLauncher: LivePermissionHostLauncher.AppLauncher? = nil,
                 appBundleURLOverride: URL? = nil,
                 peerVerifier: any PeerCodeVerifier = LivePeerCodeVerifier()) {
        self.peerVerifier = peerVerifier
        self.paths = paths
        self.buildCommit = buildCommit
        self.stopDrainMilliseconds = max(0, stopDrainMilliseconds)
        self.spawner = spawner
        self.launchTimeout = launchTimeout
        self.appLauncher = appLauncher
        self.appBundleURLOverride = appBundleURLOverride
    }

    private func connectIfRunning(nonblocking: Bool = false) throws -> PermissionHostSocket? {
        guard FileManager.default.fileExists(atPath: paths.socketURL.path) else { return nil }
        do {
            let peer = try PermissionHostSocket.connected(to: paths.socketURL, nonblocking: nonblocking)
            // Verify the listener's signed code before any request frame leaves this process.
            _ = try peerVerifier.verifyPeer(socketDescriptor: peer.descriptor)
            return peer
        } catch let error as PeerVerificationError {
            throw SmithError.untrustedPermissionHost(error)
        } catch let error as POSIXError where [.ENOENT, .ECONNREFUSED].contains(error.code) {
            return nil
        } catch let error as POSIXError where error.code == .ENAMETOOLONG {
            let environment = ProcessInfo.processInfo.environment
            let home = paths.homeURL ?? SmithPaths.homeDirectoryURL(environment: environment)
            let bundle = PermissionHostContext.current(
                environment: environment,
                homeDirectoryURL: home
            ).installedAppBundleURL
            if let bundle, !FileManager.default.fileExists(atPath: bundle.path) {
                throw SmithError.permissionHostMissing(expected: bundle.path)
            }
            throw SmithError(
                code: "permission_host_socket_path_too_long",
                message: "The Permission Host socket path is too long for macOS.",
                exitCode: .permissionOrGuardBlocked,
                retrySafe: true
            )
        }
    }

    public func isListening() throws -> Bool { try connectIfRunning(nonblocking: true) != nil }

    private func connectOrLaunch() throws -> PermissionHostSocket {
        if let peer = try connectIfRunning() { return peer }
        // One cold-start deadline covers lock acquisition, native app open, and waiting for the socket.
        let deadline = ContinuousClock.now + launchTimeout
        let launchLock = try acquireLaunchLock(deadline: deadline)
        defer {
            if launchLock >= 0 {
                _ = flock(launchLock, LOCK_UN)
                close(launchLock)
            }
        }
        if let peer = try connectIfRunning() { return peer }
        var launchError: LivePermissionHostLauncher.LaunchErrorBox?
        if let spawner {
            try spawner(paths)
        } else {
            launchError = try LivePermissionHostLauncher.beginWarmHostLaunch(
                paths: paths,
                deadline: deadline,
                appLauncher: appLauncher,
                appBundleURLOverride: appBundleURLOverride
            )
        }
        repeat {
            if let peer = try connectIfRunning() { return peer }
            if launchError?.error != nil {
                throw SmithError(
                    code: "permission_host_launch_failed",
                    message: "Could not open Cobblesmith.app.",
                    exitCode: .permissionOrGuardBlocked,
                    retrySafe: true
                )
            }
            Thread.sleep(forTimeInterval: 0.025)
        } while ContinuousClock.now < deadline
        throw SmithError.permissionHostStartTimeout
    }

    public func sendOneShot(_ request: PermissionHostWireRequest) async throws -> PermissionHostWireResponse {
        guard request.kind == .oneShot else { throw POSIXError(.EINVAL) }
        return try await permissionHostIO {
            try exchange(request) { try $0.receive(PermissionHostFrame.self) }
        }
    }

    public func sendStreaming(_ request: PermissionHostWireRequest, onLine: @escaping @Sendable (String) -> Void,
                              shouldTerminate: (@Sendable () -> Bool)? = nil) async throws -> Int32 {
        guard request.kind == .streaming else { throw POSIXError(.EINVAL) }
        let cancellation = StreamCancellation()
        return try await withTaskCancellationHandler {
            try await permissionHostIO {
                try exchange(request) { peer in
                    cancellation.attach(peer)
                    let monitor = shouldTerminate.map { shouldTerminate in
                        let timer = DispatchSource.makeTimerSource(queue: .global())
                        timer.schedule(deadline: .now(), repeating: .milliseconds(25))
                        timer.setEventHandler { if shouldTerminate() { cancellation.cancel() } }
                        timer.resume()
                        return timer
                    }
                    defer { monitor?.cancel() }
                    do {
                        while true {
                            let frame = try peer.receive(PermissionHostFrame.self)
                            if case let .line(line) = frame { onLine(line) } else { return frame }
                        }
                    } catch {
                        if cancellation.isCancelled { return .result(.init(exitCode: 0)) }
                        throw error
                    }
                }.exitCode
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Opens a streaming request, passes the first emitted line to `body`, and holds the peer socket open
    /// until `body` exits (or this process dies), tying host-side temporary cleanup directly to peer EOF.
    public func withStreamingLease(
        _ request: PermissionHostWireRequest,
        body: (String) async throws -> PermissionHostOneShotResult
    ) async throws -> PermissionHostOneShotResult {
        guard request.buildCommit == buildCommit else { throw POSIXError(.EINVAL) }
        let (peer, line): (PermissionHostSocket, String) = try await permissionHostIO {
            for attempt in 0...1 {
                let socket = try connectOrLaunch()
                let frame: PermissionHostFrame
                do {
                    try socket.send(request)
                    frame = try socket.receive(PermissionHostFrame.self)
                } catch {
                    socket.disconnect()
                    throw error
                }
                switch try {
                    do { return try frame.checked() } catch { socket.disconnect(); throw error }
                }() {
                case let .line(firstLine):
                    return (socket, firstLine)
                case let .mismatch(instance) where attempt == 0:
                    socket.disconnect()
                    _ = try stopRunning(instance: instance)
                case .mismatch:
                    socket.disconnect()
                    throw SmithError(
                        code: "permission_host_version_mismatch",
                        message: "Install the matching Cobblesmith.app.",
                        exitCode: .permissionOrGuardBlocked,
                        retrySafe: true
                    )
                default:
                    socket.disconnect()
                    throw POSIXError(.EPROTO)
                }
            }
            throw POSIXError(.EPROTO)
        }
        defer { peer.disconnect() }
        return try await body(line)
    }

    private func exchange(_ request: PermissionHostWireRequest,
                          receive: (PermissionHostSocket) throws -> PermissionHostFrame)
        throws -> PermissionHostWireResponse {
        guard request.buildCommit == buildCommit else { throw POSIXError(.EINVAL) }
        for attempt in 0...1 {
            let peer = try connectOrLaunch()
            let frame: PermissionHostFrame
            do {
                try peer.send(request)
            } catch let error as POSIXError where error.code == .EMSGSIZE {
                throw SmithError(
                    code: "permission_host_frame_too_large",
                    message: "Request exceeded the \(PermissionHostSocket.maxFrameBytes)-byte host frame limit.",
                    exitCode: .usageError,
                    retrySafe: false
                )
            } catch where request.lane.isSerializedWrite {
                throw SmithError(code: "uncertain_write", message: "Lost the Permission Host Write Receipt.",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            do {
                frame = try receive(peer)
            } catch where request.lane.isSerializedWrite {
                throw SmithError(code: "uncertain_write", message: "Lost the Permission Host Write Receipt.",
                                  exitCode: .runtimeOrUncertainFailure, retrySafe: false)
            }
            switch try frame.checked() {
            case let .result(result): return result
            case let .mismatch(instance) where attempt == 0:
                _ = try stopRunning(instance: instance)
            case .mismatch:
                throw SmithError(
                    code: "permission_host_version_mismatch",
                    message: "Install the matching Cobblesmith.app.",
                    exitCode: .permissionOrGuardBlocked,
                    retrySafe: true
                )
            default: throw POSIXError(.EPROTO)
            }
        }
        throw POSIXError(.EPROTO)
    }

    public func stopHostAsync(
        force: Bool = false,
        onForceCleanup: (@Sendable () throws -> Void)? = nil
    ) async throws -> PermissionHostStopResult {
        try await permissionHostIO {
            try force
                ? cleanOrSignal(force: true, onForceCleanup: onForceCleanup)
                : stopRunning(instance: nil, onForceCleanup: onForceCleanup)
        }
    }
}

private extension PermissionHostClient {
    func stopRunning(
        instance: UUID?,
        onForceCleanup: (@Sendable () throws -> Void)? = nil
    ) throws -> PermissionHostStopResult {
        var targetInstance = instance
        for attempt in 0...1 {
            guard let peer = try connectIfRunning() else {
                return try cleanOrSignal(force: false, onForceCleanup: onForceCleanup)
            }
            peer.setTimeouts(sendMilliseconds: 2_000, receiveMilliseconds: stopDrainMilliseconds + 2_000)
            var request = PermissionHostWireRequest(kind: .stopHost, lane: .concurrent, buildCommit: buildCommit,
                                                    callerCwd: "", callerInteractiveTTY: false, arguments: [])
            request.expectedInstance = targetInstance
            request.drainMilliseconds = stopDrainMilliseconds
            let frame: PermissionHostFrame
            do {
                try peer.send(request)
                frame = try peer.receive(PermissionHostFrame.self).checked()
            } catch let error as POSIXError where [.EAGAIN, .EWOULDBLOCK, .ETIMEDOUT].contains(error.code) {
                throw SmithError.permissionHostBusy
            }
            switch frame {
            case let .stopped(result):
                return result
            case let .mismatch(runningInstance) where targetInstance == nil && attempt == 0:
                targetInstance = runningInstance
            default:
                throw POSIXError(.EPROTO)
            }
        }
        throw POSIXError(.EPROTO)
    }

    /// Serializes cold Permission Host launches within the caller's bounded launch deadline.
    func acquireLaunchLock(deadline: ContinuousClock.Instant) throws -> Int32 {
        let dir = try paths.openOwnedDirectory(create: true)
        defer { close(dir) }
        let lockPath = paths.directory.appendingPathComponent(".permission-host-launch.lock").path
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return -1 }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno != EWOULDBLOCK || ContinuousClock.now >= deadline {
                close(descriptor)
                throw SmithError.permissionHostStartTimeout
            }
            Thread.sleep(forTimeInterval: 0.015)
        }
        return descriptor
    }

    // Exclude cold starters while removing stale state. Only an explicit force request takes the signal path.
    func cleanOrSignal(
        force: Bool,
        onForceCleanup: (@Sendable () throws -> Void)? = nil
    ) throws -> PermissionHostStopResult {
        let alreadyStoppedHint = "The Permission Host is already stopped."
        let lock: Int32
        do {
            lock = try paths.openOwnedDirectory(create: false)
        } catch let error as POSIXError where error.code == .ENOENT {
            try onForceCleanup?()
            return .init(stopped: true, wasRunning: false, hint: alreadyStoppedHint)
        }
        defer { close(lock) }
        let running = flock(lock, LOCK_EX | LOCK_NB) != 0
        if running {
            guard errno == EWOULDBLOCK, force else { throw SmithError.permissionHostBusy }
            guard let data = try? Data(contentsOf: paths.stateURL),
                  let record = try? JSONDecoder().decode(PermissionHostStateRecord.self, from: data) else {
                throw SmithError.permissionHostBusy
            }
            try record.signalVerifiedOwner(paths: paths, signal: SIGTERM)
            let graceDeadline = ContinuousClock.now + .milliseconds(stopDrainMilliseconds)
            var acquired = false
            while ContinuousClock.now < graceDeadline {
                if flock(lock, LOCK_EX | LOCK_NB) == 0 { acquired = true; break }
                guard errno == EWOULDBLOCK else { throw SmithError.permissionHostBusy }
                Thread.sleep(forTimeInterval: 0.01)
            }
            if !acquired {
                try record.signalVerifiedOwner(paths: paths, signal: SIGKILL)
                let killDeadline = ContinuousClock.now + .milliseconds(max(1000, stopDrainMilliseconds))
                while flock(lock, LOCK_EX | LOCK_NB) != 0 {
                    guard errno == EWOULDBLOCK, ContinuousClock.now < killDeadline else {
                        throw SmithError.permissionHostBusy
                    }
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
        }
        try onForceCleanup?()
        try paths.remove(paths.socketURL, type: S_IFSOCK)
        try paths.remove(paths.stateURL, type: S_IFREG)
        return .init(stopped: true, wasRunning: running, hint: running ? nil : alreadyStoppedHint)
    }
}

private final class StreamCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private weak var peer: PermissionHostSocket?
    var isCancelled: Bool { lock.withLock { cancelled } }

    func attach(_ peer: PermissionHostSocket) {
        let shouldDisconnect = lock.withLock {
            self.peer = peer
            return cancelled
        }
        if shouldDisconnect { peer.disconnect() }
    }

    func cancel() {
        let connected = lock.withLock {
            cancelled = true
            return peer
        }
        connected?.disconnect()
    }
}
