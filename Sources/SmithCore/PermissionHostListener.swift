import Darwin
import Foundation

final class PermissionHostListener {
    private let paths: PermissionHostPaths
    private let lock: Int32
    private let source: DispatchSourceRead
    private var closed = false

    init(paths: PermissionHostPaths, record: PermissionHostStateRecord, peerVerifier: any PeerCodeVerifier,
         accept: @escaping @Sendable (PermissionHostSocket) -> Void) throws {
        self.paths = paths
        lock = try paths.openOwnedDirectory(create: true)
        do {
            guard flock(lock, LOCK_EX | LOCK_NB) == 0, fchmod(lock, 0o700) == 0 else {
                throw PermissionHostSocket.failure()
            }
            try paths.remove(paths.socketURL, type: S_IFSOCK)
            let listener = try PermissionHostSocket()
            try listener.withAddress(paths.socketURL) { Darwin.bind(listener.descriptor, $0, $1) }
            do {
                guard chmod(paths.socketURL.path, 0o600) == 0,
                      fcntl(listener.descriptor, F_SETFL, O_NONBLOCK) == 0,
                      listen(listener.descriptor, SOMAXCONN) == 0 else { throw PermissionHostSocket.failure() }
                try JSONEncoder().encode(record).write(to: paths.stateURL, options: .atomic)
            } catch {
                unlink(paths.socketURL.path)
                throw error
            }
            source = DispatchSource.makeReadSource(fileDescriptor: listener.descriptor, queue: .global())
            source.setEventHandler {
                let descriptor = Darwin.accept(listener.descriptor, nil, nil)
                guard let peer = try? PermissionHostSocket(owning: descriptor),
                      fcntl(descriptor, F_SETFL, 0) == 0,
                      peer.peerEffectiveUID == geteuid() else { return }
                // An unverified peer is dropped before a single request byte is read.
                guard (try? peerVerifier.verifyPeer(socketDescriptor: descriptor)) != nil else {
                    return peer.disconnect()
                }
                peer.setTimeouts(sendMilliseconds: 10_000, receiveMilliseconds: 5_000)
                accept(peer)
            }
            source.resume()
        } catch {
            Darwin.close(lock)
            throw error
        }
    }

    func close(removingState: Bool) {
        guard !closed else { return }
        closed = true
        source.cancel()
        unlink(paths.socketURL.path)
        if removingState { unlink(paths.stateURL.path) }
        _ = flock(lock, LOCK_UN)
        Darwin.close(lock)
    }

    deinit {
        close(removingState: true)
    }
}

struct PermissionHostConfigCache {
    private struct Stamp: Equatable {
        let inode: ino_t
        let seconds: Int
        let nanos: Int
        let size: off_t
    }

    let url: URL
    private var stamp: Stamp?
    private var loaded = false
    private(set) var config = SmithConfig.default

    init(url: URL) { self.url = url }

    mutating func refresh() throws -> Bool {
        var info = stat()
        let current: Stamp?
        if stat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else {
                throw SmithError(code: "invalid_config", message: "Expected a configuration file at \(url.path).",
                                  exitCode: .usageError)
            }
            current = Stamp(inode: info.st_ino, seconds: info.st_mtimespec.tv_sec,
                            nanos: info.st_mtimespec.tv_nsec, size: info.st_size)
        } else if errno == ENOENT {
            current = nil
        } else {
            throw SmithError(code: "invalid_config", message: "Cannot inspect configuration at \(url.path).",
                              exitCode: .usageError)
        }
        guard !loaded || stamp != current else { return false }
        config = try SmithConfigLoader.load(from: url)
        stamp = current
        loaded = true
        return true
    }
}
