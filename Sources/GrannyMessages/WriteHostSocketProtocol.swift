import Darwin
import Foundation
import GrannyCore

public struct WriteHostWireRequest: Codable, Sendable, Equatable {
    public let action: String
    public let payload: Data

    public init(action: String, payload: Data = Data()) {
        self.action = action
        self.payload = payload
    }
}

public struct WriteHostWireResponse: Codable, Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String

    public init(exitCode: Int32, stdout: String) {
        self.exitCode = exitCode
        self.stdout = stdout
    }

    public init(error: any Error) {
        let failure = error as? GrannyError
            ?? GrannyError(code: "write_host_error", message: error.localizedDescription)
        exitCode = failure.exitCode.rawValue
        let envelope = GrannyErrorEnvelope(error: failure)
        stdout = (try? GrannyJSON.encodeToString(envelope, preservingFalseFor: ["retrySafe"],
                                                 preservingEmptyArraysFor: ["handles"])) ?? "{}"
    }

    func checked() throws -> Self {
        if exitCode != 0, let envelope = try? JSONDecoder().decode(GrannyErrorEnvelope.self, from: Data(stdout.utf8)) {
            let error = envelope.error
            throw GrannyError(code: error.code, message: error.message,
                             exitCode: GrannyExitCode(rawValue: exitCode) ?? .runtimeOrUncertainFailure,
                             missingPermission: error.missingPermission, status: error.status,
                             responsibleBundle: error.responsibleBundle, remediation: error.remediation,
                             retrySafe: error.retrySafe, hint: error.hint, nextCommand: error.nextCommand,
                             candidates: error.candidates, newMessages: error.newMessages)
        }
        return self
    }
}

private enum HostSocket {
    static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func descriptor() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw failure() }
        guard configure(descriptor) else {
            let error = failure()
            close(descriptor)
            throw error
        }
        return descriptor
    }

    static func configure(_ descriptor: Int32) -> Bool {
        var enabled: Int32 = 1
        let size = socklen_t(MemoryLayout.size(ofValue: enabled))
        return setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, size) == 0 &&
            fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
    }

    static func address(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard status == 0 else { throw failure() }
    }

    static func removeSocketIfPresent(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw failure()
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else { throw POSIXError(.EEXIST) }
        guard unlink(url.path) == 0 else { throw failure() }
    }

    static func connected(_ url: URL, nonblocking: Bool = false) throws -> Int32 {
        let descriptor = try descriptor()
        do {
            if nonblocking && fcntl(descriptor, F_SETFL, O_NONBLOCK) < 0 { throw failure() }
            try address(url.path) { Darwin.connect(descriptor, $0, $1) }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    // One request per connection. A half-close frames the request independently of stream fragmentation.
    static func write<T: Encodable>(_ value: T, to descriptor: Int32) throws {
        let data = try JSONEncoder().encode(value)
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, base.advanced(by: offset), buffer.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw failure() }
                offset += count
            }
        }
        guard shutdown(descriptor, SHUT_WR) == 0 else { throw failure() }
    }

    static func read<T: Decodable>(_ type: T.Type, from descriptor: Int32) throws -> T {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw failure() }
            if count == 0 { break }
            data.append(buffer, count: count)
        }
        return try JSONDecoder().decode(type, from: data)
    }
}

/// Raised when the warm write host closes or corrupts the response AFTER receiving a write request.
public struct WriteHostPostDispatchDisconnectError: Error, Sendable, Equatable {
    public let detail: String

    public init(detail: String) {
        self.detail = detail
    }
}

public struct MessagesWriteHostClient: Sendable {
    private let paths: WriteHostPaths

    public init(paths: WriteHostPaths) { self.paths = paths }

    public func isListening() throws -> Bool {
        do {
            close(try HostSocket.connected(paths.socketURL))
            return true
        } catch let error as POSIXError where [.ENOENT, .ECONNREFUSED].contains(error.code) {
            return false
        }
    }

    public func send(_ request: WriteHostWireRequest) throws -> WriteHostWireResponse {
        let descriptor = try HostSocket.connected(paths.socketURL)
        defer { close(descriptor) }
        try HostSocket.write(request, to: descriptor)
        let response: WriteHostWireResponse
        do {
            response = try HostSocket.read(WriteHostWireResponse.self, from: descriptor)
        } catch {
            if request.action != "stop-host" {
                throw WriteHostPostDispatchDisconnectError(detail: error.localizedDescription)
            }
            throw error
        }
        return try response.checked()
    }

    public func stopHost(force: Bool = false) throws -> WriteHostStopResult {
        if force { return try cleanHost(force: true) }
        do {
            let response = try send(.init(action: "stop-host"))
            return try JSONDecoder().decode(WriteHostStopResult.self, from: Data(response.stdout.utf8))
        } catch let error as POSIXError where [.ENOENT, .ECONNREFUSED].contains(error.code) {
            return try cleanHost(force: false)
        }
    }

    // Use the listener's directory lock to exclude a new cold starter throughout file cleanup.
    private func cleanHost(force: Bool) throws -> WriteHostStopResult {
        let parent = paths.socketURL.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if directory < 0 && errno == ENOENT { return .init(stopped: true, wasRunning: false) }
        guard directory >= 0 else { throw HostSocket.failure() }
        defer { close(directory) }
        let runtime = LiveWriteHostRuntime(paths: paths)
        var observed: [WriteHostProcessIdentity] = []
        let running = flock(directory, LOCK_EX | LOCK_NB) != 0
        if running {
            guard errno == EWOULDBLOCK, force else { throw POSIXError(.EBUSY) }
            observed = try killHost(runtime: runtime)
            let deadline = ContinuousClock.now + .seconds(1)
            while flock(directory, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK, ContinuousClock.now < deadline else { throw POSIXError(.EBUSY) }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        try paths.cleanSecondaries(runtime: runtime, observedBeforeStop: observed)
        try HostSocket.removeSocketIfPresent(paths.socketURL)
        guard unlink(paths.stateURL.path) == 0 || errno == ENOENT else { throw HostSocket.failure() }
        return .init(stopped: true, wasRunning: running, hint: running ? nil : "The write host is already stopped.")
    }

    private func killHost(runtime: LiveWriteHostRuntime) throws -> [WriteHostProcessIdentity] {
        guard let state = try paths.readState(), state.hostPid > 1,
              state.hostPid != getpid(), let start = LiveWriteHostRuntime.startTime(state.hostPid),
              try ownsListener(state, started: start) else { throw POSIXError(.EBUSY) }
        let observed = runtime.listMessagesProcesses().filter(\.isSecondaryMessagesInstance)
        guard LiveWriteHostRuntime.startTime(state.hostPid) == start else { throw POSIXError(.ESRCH) }
        guard kill(state.hostPid, SIGKILL) == 0 || errno == ESRCH else { throw HostSocket.failure() }
        return observed
    }

    private func ownsListener(_ state: WriteHostStateRecord, started: Double) throws -> Bool {
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_name(state.hostPid, &name, UInt32(name.count)) > 0,
              name.starts(with: "granny".utf8CString)
        else { return false }
        if let expected = state.hostStartTime {
            return expected == started && LiveWriteHostRuntime.process(
                state.hostPid, holds: paths.socketURL.deletingLastPathComponent().path
            )
        }
        // Older records omit the host birth time. Ask the kernel for the peer PID without sending a request.
        let socket = try HostSocket.connected(paths.socketURL, nonblocking: true)
        defer { close(socket) }
        var owner: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: owner))
        return getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &owner, &size) == 0 && owner == state.hostPid
    }

    /// Runs blocking `AF_UNIX` request I/O off Swift's cooperative pool so in-process server tasks cannot starve.
    public func sendAsync(_ request: WriteHostWireRequest) async throws -> WriteHostWireResponse {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try send(request))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Runs blocking `stop-host` socket I/O off Swift's cooperative pool.
    public func stopHostAsync(force: Bool = false, restartMessages: Bool = false) async throws -> WriteHostStopResult {
        try await stopHostAsync(force: force, restartMessages: restartMessages, restart: LiveWriteHostRuntime.restart)
    }

    func stopHostAsync(force: Bool, restartMessages: Bool, restart: () async throws -> Void)
        async throws -> WriteHostStopResult {
        let result: WriteHostStopResult = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try stopHost(force: force))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        if restartMessages { try await restart() }
        return result
    }
}

final class WriteHostListener: @unchecked Sendable {
    private let paths: WriteHostPaths
    private let source: DispatchSourceRead
    private let directory: Int32

    init(paths: WriteHostPaths, accept: @escaping @Sendable (WriteHostWireRequest, Int32) -> Void) throws {
        self.paths = paths
        let parent = paths.socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw HostSocket.failure() }
        do {
            // Hold the directory lock through unlink at shutdown. Two cold starters cannot replace a live socket.
            guard flock(directory, LOCK_EX | LOCK_NB) == 0, fchmod(directory, 0o700) == 0 else {
                throw HostSocket.failure()
            }
            let descriptor = try Self.bindSocket(paths)
            source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global())
            source.setEventHandler { Self.acceptClient(descriptor, accept: accept) }
            source.setCancelHandler { close(descriptor) }
        } catch {
            close(directory)
            throw error
        }
    }

    private static func bindSocket(_ paths: WriteHostPaths) throws -> Int32 {
        if try MessagesWriteHostClient(paths: paths).isListening() { throw POSIXError(.EADDRINUSE) }
        try HostSocket.removeSocketIfPresent(paths.socketURL)
        let descriptor = try HostSocket.descriptor()
        do {
            try HostSocket.address(paths.socketURL.path) { Darwin.bind(descriptor, $0, $1) }
            guard chmod(paths.socketURL.path, 0o600) == 0, listen(descriptor, SOMAXCONN) == 0,
                  fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
                let error = HostSocket.failure()
                unlink(paths.socketURL.path)
                throw error
            }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    private static func acceptClient(
        _ listener: Int32, accept: @escaping @Sendable (WriteHostWireRequest, Int32) -> Void
    ) {
        let client = Darwin.accept(listener, nil, nil)
        guard client >= 0 else { return }
        guard HostSocket.configure(client), fcntl(client, F_SETFL, 0) == 0 else {
            close(client)
            return
        }
        DispatchQueue.global().async {
            do {
                let request = try HostSocket.read(WriteHostWireRequest.self, from: client)
                accept(request, client)
            } catch {
                close(client)
            }
        }
    }

    static func reply(_ response: WriteHostWireResponse, to client: Int32) {
        defer { close(client) }
        try? HostSocket.write(response, to: client)
    }

    func resume() { source.resume() }

    func closeListener(removingState: Bool = true) {
        source.cancel()
        unlink(paths.socketURL.path)
        if removingState { unlink(paths.stateURL.path) }
        close(directory)
    }
}
