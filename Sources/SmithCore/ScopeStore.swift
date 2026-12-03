import Darwin
import Foundation

/// Reads and atomically rewrites `~/.config/cobble/scopes.json`, enforcing exact owner-only `0600` permissions.
public struct ScopeStore: Sendable {
    struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int
        let size: off_t
        let mode: mode_t
    }

    public let url: URL

    public init(url: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.url = url ?? Self.defaultURL(environment: environment)
    }

    public static func defaultURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("cobble", isDirectory: true)
            .appendingPathComponent("scopes.json", isDirectory: false)
    }

    /// Loads `scopes.json` from a single `O_NOFOLLOW` descriptor, failing closed on missing, unsafe, or bad JSON.
    public func load() throws -> ScopeFileDocument {
        guard let (_, document) = try openAndRead(previous: nil) else {
            throw SmithError.invalidScopes("No scopes file exists.")
        }
        return document
    }

    /// As `load()`, except that a missing file returns an empty document for the owner's first `scope create`.
    public func loadIfPresent() throws -> ScopeFileDocument {
        try openAndRead(previous: nil)?.1 ?? ScopeFileDocument()
    }

    /// Serializes concurrent `scope create` / `scope revoke` mutations across processes via an advisory file lock.
    public func mutate<T>(_ transform: (inout ScopeFileDocument) throws -> T) throws -> T {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockPath = directory.appendingPathComponent(".scopes.lock", isDirectory: false).path
        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else {
            throw SmithError(code: "scopes_write_failed", message: "Could not open the scopes lock file.",
                             exitCode: .runtimeOrUncertainFailure)
        }
        defer {
            _ = flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        guard flock(lockFD, LOCK_EX) == 0 else {
            throw SmithError(code: "scopes_write_failed", message: "Could not lock the scopes file.",
                             exitCode: .runtimeOrUncertainFailure)
        }
        var document = try loadIfPresent()
        let result = try transform(&document)
        try save(document)
        return result
    }

    /// Writes through an exclusive `0600` temp file and `rename`, so digests are never group/world readable.
    public func save(_ document: ScopeFileDocument) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".scopes.\(UUID().uuidString).tmp", isDirectory: false)
        do {
            let data = try encoder.encode(document)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let descriptor = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            guard fchmod(descriptor, 0o600) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            try handle.write(contentsOf: data + Data("\n".utf8))
            try handle.synchronize()
            try handle.close()
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temp.path)
            throw SmithError(code: "scopes_write_failed", message: "Could not write the scopes file.",
                             exitCode: .runtimeOrUncertainFailure)
        }
    }

    /// Opens with `O_NOFOLLOW`, validates `fstat` on that exact descriptor, and reads only when `stamp != previous`.
    func openAndRead(previous: (Stamp, ScopeFileDocument)?) throws -> (Stamp, ScopeFileDocument)? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            if errno == ELOOP {
                throw SmithError.invalidScopes("The scopes file must be a regular file, not a symlink.")
            }
            throw SmithError.invalidScopes("Cannot open the scopes file.")
        }
        defer { close(descriptor) }

        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            throw SmithError.invalidScopes("Cannot inspect the scopes file.")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw SmithError.invalidScopes("The scopes file must be a regular file.")
        }
        guard (info.st_mode & 0o7777) == 0o600, info.st_uid == getuid() else {
            throw SmithError.invalidScopes("The scopes file must be owned by you with mode 0600.")
        }
        let current = Stamp(
            device: info.st_dev, inode: info.st_ino,
            seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec,
            size: info.st_size, mode: info.st_mode
        )
        if let previous, previous.0 == current {
            return previous
        }
        let data = try readAll(descriptor: descriptor)
        return (current, try decode(data))
    }

    private func readAll(descriptor: Int32) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw SmithError.invalidScopes("Cannot read the scopes file.") }
            if count == 0 { return data }
            data.append(buffer, count: count)
        }
    }

    private func decode(_ data: Data) throws -> ScopeFileDocument {
        guard let document = try? JSONDecoder().decode(ScopeFileDocument.self, from: data) else {
            throw SmithError.invalidScopes("The scopes file is not valid scopes JSON.")
        }
        guard document.version == ScopeFileDocument.supportedVersion else {
            throw SmithError.invalidScopes("Unsupported scopes file version \(document.version).")
        }
        guard document.scopes.values.allSatisfy({ ScopeToken.isDigest($0.tokenSha256) }) else {
            throw SmithError.invalidScopes("Every scope needs a 64-character lowercase SHA-256 token digest.")
        }
        return document
    }
}

/// In-memory scopes cache: an unchanged file costs one `open`+`fstat` with zero JSON parsing or Keychain I/O.
struct ScopeFileCache {
    private let store: ScopeStore
    private var cached: (ScopeStore.Stamp, ScopeFileDocument)?

    init(store: ScopeStore) { self.store = store }

    mutating func current() throws -> ScopeFileDocument {
        do {
            guard let next = try store.openAndRead(previous: cached) else {
                cached = nil
                throw SmithError.invalidScopes("No scopes file exists.")
            }
            cached = next
            return next.1
        } catch {
            cached = nil
            throw error
        }
    }
}
