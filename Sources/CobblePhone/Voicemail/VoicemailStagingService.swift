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
        _ = (id, temporaryRoot)
        throw SmithError(code: "unimplemented", message: "VoicemailStagingService is not yet implemented.")
    }
}
