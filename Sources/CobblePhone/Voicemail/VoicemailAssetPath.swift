import Darwin
import Foundation
import SmithCore

/// Resolves and opens local Voicemail audio assets inside `Data Store/Assets` without parsing media.
public enum VoicemailAssetPath {
    public static let allowedExtensions: Set<String> = ["amr", "m4a", "mov"]
    public static let maxAssetBytes: Int64 = 104_857_600
    public static let streamChunkBytes = 65_536

    /// The descriptor stays pinned to the verified inode throughout the copy.
    struct Asset {
        let id: String
        let fileType: String
        var mimeType: String? { VoicemailSchemaConstants.mimeType(forFileType: fileType) }
        fileprivate let input: FileHandle

        func copy(to output: FileHandle, shouldCancel: () -> Bool = { false }) throws -> Int {
            var bytes = 0
            while let chunk = try input.read(upToCount: streamChunkBytes), !chunk.isEmpty {
                if shouldCancel() { throw CancellationError() }
                bytes += chunk.count
                guard bytes <= maxAssetBytes else { throw PhoneErrors.voicemailAssetTooLarge() }
                try output.write(contentsOf: chunk)
            }
            if shouldCancel() { throw CancellationError() }
            guard bytes > 0 else { throw PhoneErrors.icloudOnly(id: id) }
            return bytes
        }
    }

    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private static let fileFlags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC

    static func withAsset<Result>(
        id: String, dataStoreURL: URL, environment: any SystemEnvironment, executionMode: DoctorExecutionMode,
        _ body: (Asset) throws -> Result
    ) throws -> Result {
        let service = VoicemailService(
            dataStoreURL: dataStoreURL, environment: environment, executionMode: executionMode
        )
        let (row, canonicalID) = try service.record(id: id, includeTranscript: false)
        let fileType = try audioFileType(for: row, id: canonicalID)
        let directory = try openDirectory(dataStoreURL.path, relativeTo: AT_FDCWD, id: canonicalID)
        defer { Darwin.close(directory) }
        let assets = try openDirectory("Assets", relativeTo: directory, id: canonicalID)
        defer { Darwin.close(assets) }
        let prefix = try openDirectory(String(canonicalID.prefix(2)), relativeTo: assets, id: canonicalID)
        defer { Darwin.close(prefix) }
        let input = try openAudio(id: canonicalID, fileType: fileType, in: prefix)
        defer { try? input.close() }
        return try body(Asset(id: canonicalID, fileType: fileType.lowercased(), input: input))
    }

    private static func audioFileType(for row: VoicemailRawRow, id: String) throws -> String {
        let kind = VoicemailSchemaConstants.kind(provider: row.provider, messageType: row.messageType)
        guard kind != .facetimeVideo else {
            throw PhoneErrors.unsupportedMedia("FaceTime video is unsupported for Voicemail audio.")
        }
        guard let fileType = row.fileType else { throw PhoneErrors.icloudOnly(id: id) }
        guard (1...8).contains(fileType.utf8.count),
              fileType.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw PhoneErrors.unsafeVoicemailAsset()
        }
        guard allowedExtensions.contains(fileType.lowercased()) else {
            throw PhoneErrors.unsupportedMedia("Unsupported Voicemail audio file type '\(fileType)'.")
        }
        return fileType
    }

    static func hasDownloadableAudio(
        id: String, kind: VoicemailKind, fileType: String?, in dataStoreURL: URL
    ) -> Bool {
        guard kind != .facetimeVideo, let fileType, (1...8).contains(fileType.utf8.count),
              fileType.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              allowedExtensions.contains(fileType.lowercased()) else { return false }
        let directory = openat(AT_FDCWD, dataStoreURL.path, directoryFlags)
        guard directory >= 0 else { return false }
        defer { Darwin.close(directory) }
        let assets = openat(directory, "Assets", directoryFlags)
        guard assets >= 0 else { return false }
        defer { Darwin.close(assets) }
        let prefix = openat(assets, String(id.prefix(2)), directoryFlags)
        guard prefix >= 0 else { return false }
        defer { Darwin.close(prefix) }
        var seen: Set<String> = []
        for ext in [fileType, fileType.lowercased(), fileType.uppercased()] where seen.insert(ext).inserted {
            var info = stat()
            if fstatat(prefix, "\(id).\(ext)", &info, AT_SYMLINK_NOFOLLOW) == 0,
               (info.st_mode & S_IFMT) == S_IFREG,
               info.st_size > 0, info.st_size <= maxAssetBytes {
                return true
            }
        }
        return false
    }

    private static func openDirectory(_ name: String, relativeTo parent: Int32, id: String) throws -> Int32 {
        let descriptor = openat(parent, name, directoryFlags)
        guard descriptor >= 0 else { throw openError(errno, id: id) }
        return descriptor
    }

    private static func openAudio(id: String, fileType: String, in directory: Int32) throws -> FileHandle {
        var seen: Set<String> = []
        for ext in [fileType, fileType.lowercased(), fileType.uppercased()] where seen.insert(ext).inserted {
            let descriptor = openat(directory, "\(id).\(ext)", fileFlags)
            if descriptor < 0 {
                let reason = errno
                if reason == ENOENT { continue }
                throw openError(reason, id: id)
            }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var info = stat()
            guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw PhoneErrors.unsafeVoicemailAsset()
            }
            guard info.st_size > 0 else { throw PhoneErrors.icloudOnly(id: id) }
            guard info.st_size <= maxAssetBytes else { throw PhoneErrors.voicemailAssetTooLarge() }
            return handle
        }
        throw PhoneErrors.icloudOnly(id: id)
    }

    private static func openError(_ reason: Int32, id: String) -> SmithError {
        switch reason {
        case ENOENT: PhoneErrors.icloudOnly(id: id)
        case EACCES, EPERM: PhoneErrors.fullDiskAccessRequired(domain: "Voicemail")
        default: PhoneErrors.unsafeVoicemailAsset()
        }
    }
}
