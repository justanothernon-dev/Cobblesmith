import Darwin
import Foundation
import SmithCore

/// Receipt returned by `cobble phone voicemail export <id> --out <path>`.
public struct VoicemailExportReceipt: Codable, Sendable, Equatable {
    public let id: String
    public let saved: String
    public let bytes: Int
    public let mimeType: String?
    public let fileType: String

    public init(id: String, saved: String, bytes: Int, mimeType: String?, fileType: String) {
        self.id = id
        self.saved = saved
        self.bytes = bytes
        self.mimeType = mimeType
        self.fileType = fileType
    }
}

/// Pure byte-copy exporter for downloaded Voicemail audio assets.
public struct VoicemailAssetExporter: Sendable {
    public let dataStoreURL: URL
    public let homeDirectoryURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode

    public init(
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        homeDirectoryURL: URL = SmithPaths.homeDirectoryURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost
    ) {
        self.dataStoreURL = dataStoreURL
        self.homeDirectoryURL = homeDirectoryURL
        self.environment = environment
        self.executionMode = executionMode
    }

    public func export(id: String, to destination: URL) throws -> VoicemailExportReceipt {
        try VoicemailAssetPath.withAsset(
            id: id, dataStoreURL: dataStoreURL, environment: environment, executionMode: executionMode
        ) { asset in
            let target = try targetURL(destination, filename: "\(asset.id).\(asset.fileType)")
            let bytes = try publish(asset, to: target)
            return VoicemailExportReceipt(
                id: asset.id, saved: target.path, bytes: bytes, mimeType: asset.mimeType, fileType: asset.fileType
            )
        }
    }

    private static let pathPolicy = SmithPathSafetyErrorPolicy(
        invalidPath: { PhoneErrors.usageError($0) },
        protectedPath: { _ in PhoneErrors.protectedOutputPath() }
    )

    private static let publishPolicy = SmithPublishErrorPolicy(
        destinationExists: { _ in PhoneErrors.overwriteRefused() },
        protectedTarget: { _ in PhoneErrors.protectedOutputPath() },
        publishFailed: SmithPublishErrorPolicy.standard.publishFailed,
        rollbackFailed: SmithPublishErrorPolicy.standard.rollbackFailed
    )

    private func targetURL(_ destination: URL, filename: String) throws -> URL {
        let path = destination.path
        guard destination.isFileURL, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !path.contains("\0"), !path.split(separator: "/").contains("..") else {
            throw PhoneErrors.usageError("Choose a direct local path for the Voicemail export.")
        }
        let context = SmithPathValidationContext(
            homeDirectories: [homeDirectoryURL] + SmithPathSafety.liveHomes(),
            additionalProtectedRoots: [dataStoreURL], policy: Self.pathPolicy
        )
        // Inspect the lexical path before validation can resolve a link to an otherwise safe directory.
        let type = try Self.entryType(at: path)
        try SmithPathSafety.validateDestinationURL(destination, context: context)
        let target = type == S_IFDIR ? destination.appendingPathComponent(filename, isDirectory: false) : destination
        return try SmithPathSafety.validatedOutputFile(target.path, context: context)
    }

    private static func entryType(at path: String) throws -> mode_t? {
        var current = ""
        var type = mode_t(S_IFDIR)
        for component in SmithPathSafety.canonicalComponents(forPath: path) {
            guard type == S_IFDIR else { throw PhoneErrors.protectedOutputPath() }
            current += "/" + component
            var info = stat()
            guard lstat(current, &info) == 0 else {
                let reason = errno
                if reason == ENOENT { return nil }
                if reason == ELOOP || reason == ENOTDIR { throw PhoneErrors.protectedOutputPath() }
                throw Self.publishPolicy.publishFailed(String(cString: strerror(reason)))
            }
            type = info.st_mode & S_IFMT
            guard type != S_IFLNK else { throw PhoneErrors.protectedOutputPath() }
        }
        return type
    }

    private func publish(_ asset: VoicemailAssetPath.Asset, to target: URL) throws -> Int {
        let parent = target.deletingLastPathComponent()
        let directory = try SmithPathSafety.openOutputDirectory(
            parent,
            createIntermediate: true,
            policy: Self.pathPolicy,
            ioError: { Self.publishPolicy.publishFailed(String(cString: strerror($0))) }
        )
        defer { close(directory) }
        var existing = stat()
        if fstatat(directory, target.lastPathComponent, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard existing.st_mode & S_IFMT == S_IFREG else { throw PhoneErrors.protectedOutputPath() }
            throw PhoneErrors.overwriteRefused()
        }
        let statErrno = errno
        guard statErrno == ENOENT else {
            if statErrno == ELOOP || statErrno == ENOTDIR { throw PhoneErrors.protectedOutputPath() }
            throw Self.publishPolicy.publishFailed(String(cString: strerror(statErrno)))
        }

        let temp = parent.appendingPathComponent(".cobble-export-\(UUID()).tmp", isDirectory: false)
        let descriptor = openat(directory, temp.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.publishPolicy.publishFailed(String(cString: strerror(errno))) }
        defer { _ = unlinkat(directory, temp.lastPathComponent, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let bytes: Int
        do {
            bytes = try asset.copy(to: handle)
            try handle.synchronize()
            try handle.close()
        } catch let error as SmithError {
            throw error
        } catch {
            throw Self.publishPolicy.publishFailed(error.localizedDescription)
        }
        try SmithPublishedFile.publishAll(
            [.init(temp: temp, destination: target)],
            context: .init(directory: parent, outputFD: directory, scratch: parent, overwrite: false,
                           policy: Self.publishPolicy)
        )
        return bytes
    }
}
