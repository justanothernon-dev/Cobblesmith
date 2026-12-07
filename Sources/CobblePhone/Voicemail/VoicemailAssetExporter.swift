import Foundation
import SmithCore

/// Receipt returned by `cobble voicemail export <id> --out <path>`.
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
        _ = (id, destination)
        throw SmithError(code: "unimplemented", message: "VoicemailAssetExporter is not yet implemented.")
    }
}
