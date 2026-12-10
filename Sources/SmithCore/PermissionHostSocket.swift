import Darwin
import Foundation

/// Keeping the descriptor in a retained object prevents a queued poll or write from using a recycled descriptor.
final class PermissionHostSocket: Sendable {
    static let maxFrameBytes = 32 * 1024 * 1024

    let descriptor: Int32

    init(owning descriptor: Int32) throws {
        guard descriptor >= 0 else { throw Self.failure() }
        self.descriptor = descriptor
        var enabled: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else { throw Self.failure() }
    }

    convenience init() throws { try self.init(owning: socket(AF_UNIX, SOCK_STREAM, 0)) }
    deinit { close(descriptor) }

    static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func connected(to url: URL, nonblocking: Bool = false) throws -> PermissionHostSocket {
        let peer = try PermissionHostSocket()
        if nonblocking, fcntl(peer.descriptor, F_SETFL, O_NONBLOCK) != 0 { throw failure() }
        try peer.withAddress(url) { Darwin.connect(peer.descriptor, $0, $1) }
        return peer
    }

    func withAddress(_ url: URL, operation: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws {
        var address = sockaddr_un()
        let bytes = url.path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                operation($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw Self.failure() }
    }

    var processID: pid_t? {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 else { return nil }
        return pid
    }

    /// The kernel audit token names one process instance, so a recycled pid cannot impersonate the peer.
    static func peerAuditToken(descriptor: Int32) throws -> Data {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              length == socklen_t(MemoryLayout<audit_token_t>.size) else {
            throw PeerVerificationError.untrustedPeer(reason: "peer_audit_token_unavailable (\(errno))")
        }
        return withUnsafeBytes(of: &token) { Data($0) }
    }

    var peerEffectiveUID: uid_t? {
        var euid: uid_t = 0
        var egid: gid_t = 0
        guard getpeereid(descriptor, &euid, &egid) == 0 else { return nil }
        return euid
    }

    func setTimeouts(sendMilliseconds: Int? = nil, receiveMilliseconds: Int? = nil) {
        if let sendMilliseconds {
            var timeout = Self.makeTimeval(milliseconds: sendMilliseconds)
            _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        if let receiveMilliseconds {
            var timeout = Self.makeTimeval(milliseconds: receiveMilliseconds)
            _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
    }

    private static func makeTimeval(milliseconds: Int) -> timeval {
        let clamped = max(1, milliseconds)
        return timeval(tv_sec: clamped / 1000, tv_usec: __darwin_suseconds_t((clamped % 1000) * 1000))
    }

    func disconnect() { shutdown(descriptor, SHUT_RDWR) }

    func send<T: Encodable>(_ value: T) throws {
        let payload = try JSONEncoder().encode(value)
        guard payload.count <= Self.maxFrameBytes,
              var size = UInt32(exactly: payload.count)?.bigEndian else { throw POSIXError(.EMSGSIZE) }
        try withUnsafeBytes(of: &size, writeAll)
        try payload.withUnsafeBytes(writeAll)
    }

    private func writeAll(_ buffer: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < buffer.count, let base = buffer.baseAddress {
            let count = Darwin.write(descriptor, base.advanced(by: offset), buffer.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Self.failure() }
            offset += count
        }
    }

    func receive<T: Decodable>(_ type: T.Type) throws -> T {
        let header = try readExactly(MemoryLayout<UInt32>.size)
        let size = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        guard Int(size) <= Self.maxFrameBytes else { throw POSIXError(.EMSGSIZE) }
        return try JSONDecoder().decode(type, from: readExactly(Int(size)))
    }

    private func readExactly(_ size: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: min(16_384, size))
        while data.count < size {
            let count = Darwin.read(descriptor, &buffer, min(buffer.count, size - data.count))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw count == 0 ? POSIXError(.ECONNRESET) : Self.failure() }
            data.append(buffer, count: count)
        }
        return data
    }
}

func permissionHostIO<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result(catching: body))
        }
    }
}
