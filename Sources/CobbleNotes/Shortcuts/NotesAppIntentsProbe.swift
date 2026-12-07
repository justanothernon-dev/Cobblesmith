import Foundation
import SmithCore

/// Static capability probe over `Notes.app`'s world-readable `extract.actionsdata` metadata.
public struct NotesAppIntentsProbe: Sendable {
    public static let defaultMetadataURL = URL(
        fileURLWithPath: "/System/Applications/Notes.app/Contents/Resources/Metadata.appintents/extract.actionsdata"
    )

    public let metadataURL: URL
    public let checklistStateSupportedInBridge: Bool

    public init(
        metadataURL: URL = Self.defaultMetadataURL,
        checklistStateSupportedInBridge: Bool = false
    ) {
        self.metadataURL = metadataURL
        self.checklistStateSupportedInBridge = checklistStateSupportedInBridge
    }

    public func inspect() -> NotesAppIntentsProbeResult {
        NotesAppIntentsProbeResult(metadataPresent: false, availableActions: [], missingRequirements: ["unimplemented"])
    }

    public func requireSupport(for _: NotesRichOperation) throws {
        throw SmithError(
            code: "unimplemented",
            message: "NotesAppIntentsProbe not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
