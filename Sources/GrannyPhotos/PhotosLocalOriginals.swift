import Darwin
import Foundation
import GrannyCore

enum PhotosLocalOriginals {
    static func root(in library: URL) throws -> URL {
        let root = library.appendingPathComponent("originals").standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path else {
            throw GrannyError(code: "invalid_resource", message: "The originals directory is a symbolic link.")
        }
        return root
    }

    static func containedURL(directory: String, filename: String, in root: URL) throws -> URL {
        let path = root.appendingPathComponent(directory).appendingPathComponent(filename)
        let url = path.standardizedFileURL.resolvingSymlinksInPath()
        guard url.path.hasPrefix(root.path + "/") else {
            throw GrannyError(code: "invalid_resource", message: "Original points outside the library.",
                              exitCode: .permissionOrGuardBlocked)
        }
        return url
    }

    static func digest(directory: String?, filename: String, in root: URL) -> String? {
        guard let directory, !filename.isEmpty else { return nil }
        // Keep the synchronous read on this thread and fail closed if macOS cannot disable materialization.
        let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(policy, scope)
        guard previous >= 0, setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            return nil
        }
        defer { _ = setiopolicy_np(policy, scope, previous) }

        // Foundation retains aliases such as /var. Resolve the actual path before opening without symlinks.
        guard let url = try? containedURL(directory: directory, filename: filename, in: root),
              let libraryPath = realPath(root.deletingLastPathComponent().path),
              let path = realPath(url.path), path.hasPrefix(libraryPath + "/originals/") else { return nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0 else {
            return nil
        }
        return try? PhotosExportCoordinator.digest(of: handle).hex
    }

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingCString: resolved)
    }
}
