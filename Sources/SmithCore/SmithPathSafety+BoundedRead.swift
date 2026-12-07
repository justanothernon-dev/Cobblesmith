import Darwin
import Foundation

/// Typed failures from bounded, symlink-refusing regular-file reads.
public enum SmithFileReadError: Error, Sendable, Equatable {
    case symlink
    case notFound
    case permissionDenied
    case notRegularFile
    case tooLarge(maxBytes: Int64)
    case readFailed(Int32)
}

extension SmithPathSafety {
    /// Opens `path` read-only with `O_NOFOLLOW | O_CLOEXEC` and reads a regular file bounded by `maxBytes`.
    public static func readRegularFileNoFollow(at path: String, maxBytes: Int64) throws(SmithFileReadError) -> Data {
        let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ELOOP: throw .symlink
            case ENOENT: throw .notFound
            case EACCES, EPERM: throw .permissionDenied
            default: throw .readFailed(errno)
            }
        }
        defer { close(descriptor) }
        return try readRegularFile(descriptor: descriptor, maxBytes: maxBytes)
    }

    /// Reads an already-open descriptor as a regular file bounded by `maxBytes`, retrying on `EINTR`.
    public static func readRegularFile(descriptor: Int32, maxBytes: Int64) throws(SmithFileReadError) -> Data {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw .notRegularFile
        }
        guard Int64(info.st_size) <= maxBytes else { throw .tooLarge(maxBytes: maxBytes) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw .readFailed(errno) }
            if count == 0 { break }
            guard Int64(data.count + count) <= maxBytes else { throw .tooLarge(maxBytes: maxBytes) }
            data.append(buffer, count: count)
        }
        return data
    }
}
