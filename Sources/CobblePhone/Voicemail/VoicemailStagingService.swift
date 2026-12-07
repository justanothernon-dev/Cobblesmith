import Darwin
import Foundation
import SmithCore

/// Owner-only staged copy of a Voicemail audio asset handed off for transcription.
public struct StagedVoicemail: Codable, Sendable, Equatable {
    public let id: String
    public let stagedPath: String
    public let tempDir: String
    public let fileType: String
    public let mimeType: String?

    public init(id: String, stagedPath: String, tempDir: String, fileType: String, mimeType: String? = nil) {
        self.id = id
        self.stagedPath = stagedPath
        self.tempDir = tempDir
        self.fileType = fileType
        self.mimeType = mimeType
    }
}

/// Stages one Voicemail's local audio into an `0700` `cobble-voicemail-stage-*` temporary directory.
public struct VoicemailStagingService: Sendable {
    public static let directoryPrefix = "cobble-voicemail-stage-"

    public let dataStoreURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode

    public init(
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost
    ) {
        self.dataStoreURL = dataStoreURL
        self.environment = environment
        self.executionMode = executionMode
    }

    public func stage(
        id: String,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) throws -> StagedVoicemail {
        try VoicemailAssetPath.withAsset(
            id: id, dataStoreURL: dataStoreURL, environment: environment, executionMode: executionMode
        ) { asset in
            let directory = temporaryRoot.appendingPathComponent(Self.directoryPrefix + UUID().uuidString,
                                                                 isDirectory: true)
            guard mkdir(directory.path, 0o700) == 0 else {
                throw Self.stagingError(String(cString: strerror(errno)))
            }
            do {
                let file = directory.appendingPathComponent("\(asset.id).\(asset.fileType)")
                let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard descriptor >= 0 else {
                    throw Self.stagingError(String(cString: strerror(errno)))
                }
                let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
                _ = try asset.copy(to: output, shouldCancel: { Task.isCancelled })
                try output.synchronize()
                try output.close()
                if Task.isCancelled { throw CancellationError() }
                return StagedVoicemail(id: asset.id, stagedPath: file.path, tempDir: directory.path,
                                       fileType: asset.fileType, mimeType: asset.mimeType)
            } catch let error as CancellationError {
                try? FileManager.default.removeItem(at: directory)
                throw error
            } catch let error as SmithError {
                try? FileManager.default.removeItem(at: directory)
                throw error
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw Self.stagingError(error.localizedDescription)
            }
        }
    }

    private static func stagingError(_ detail: String? = nil) -> SmithError {
        let suffix = detail.map { " (\($0))" } ?? ""
        return SmithError(
            code: "voicemail_stage_failed",
            message: "Could not create a private Voicemail staging file.\(suffix)",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: true
        )
    }
}
