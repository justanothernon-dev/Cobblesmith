import Darwin
import Foundation

/// Reads and atomically rewrites `~/.config/cobble/scopes.json`, refusing anything looser than owner-only `0600`.
public struct ScopeStore: Sendable {
    struct Stamp: Equatable {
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

    /// The scopes file, failing closed with `invalid_scopes` when it is missing, unsafe, or malformed.
    public func load() throws -> ScopeFileDocument {
        guard try inspect() != nil else { throw SmithError.invalidScopes("No scopes file exists.") }
        return try read()
    }

    /// As `load()`, except that a missing file is an empty document for the owner's first `scope create`.
    public func loadIfPresent() throws -> ScopeFileDocument {
        try inspect() == nil ? ScopeFileDocument() : try read()
    }

    /// Writes through an exclusive `0600` temp file and `rename`, so the secret digests are never group/world readable.
    public func save(_ document: ScopeFileDocument) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".scopes.\(UUID().uuidString).tmp", isDirectory: false)
        do {
            let data = try encoder.encode(document)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let descriptor = open(temp.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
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

    /// `nil` when no file exists; throws for a symlink, a non-regular file, another owner, or group/other bits.
    func inspect() throws -> Stamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw SmithError.invalidScopes("Cannot inspect the scopes file.")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw SmithError.invalidScopes("The scopes file must be a regular file, not a symlink.")
        }
        guard info.st_mode & 0o077 == 0, info.st_uid == getuid() else {
            throw SmithError.invalidScopes("The scopes file must be owned by you with mode 0600.")
        }
        return Stamp(inode: info.st_ino, seconds: info.st_mtimespec.tv_sec, nanos: info.st_mtimespec.tv_nsec,
                     size: info.st_size, mode: info.st_mode)
    }

    func read() throws -> ScopeFileDocument {
        guard let data = try? Data(contentsOf: url),
              let document = try? JSONDecoder().decode(ScopeFileDocument.self, from: data)
        else { throw SmithError.invalidScopes("The scopes file is not valid scopes JSON.") }
        guard document.version == ScopeFileDocument.supportedVersion else {
            throw SmithError.invalidScopes("Unsupported scopes file version \(document.version).")
        }
        guard document.scopes.values.allSatisfy({ ScopeToken.isDigest($0.tokenSha256) }) else {
            throw SmithError.invalidScopes("Every scope needs a 64-character lowercase SHA-256 token digest.")
        }
        return document
    }
}

/// In-memory copy of the scopes file: an unchanged file costs one `lstat` and no read, parse, or Keychain call.
struct ScopeFileCache {
    private let store: ScopeStore
    private var stamp: ScopeStore.Stamp?
    private var document: ScopeFileDocument?

    init(store: ScopeStore) { self.store = store }

    mutating func current() throws -> ScopeFileDocument {
        do {
            guard let current = try store.inspect() else { throw SmithError.invalidScopes("No scopes file exists.") }
            if let document, stamp == current { return document }
            let loaded = try store.read()
            stamp = current
            document = loaded
            return loaded
        } catch {
            stamp = nil
            document = nil
            throw error
        }
    }
}
