import Foundation
import GrannyCore

/// Coordinates decoding, engine execution, and compact JSON result shaping for local audio files.
public struct TranscriptionService: Sendable {
    public let engine: any TranscriptionEngine
    public let temporaryRoot: URL

    public init(
        engine: any TranscriptionEngine,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) {
        self.engine = engine
        self.temporaryRoot = temporaryRoot
    }

    public func transcribeFile(
        at url: URL,
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionResultItem {
        _ = (url, options)
        throw GrannyError(
            code: "not_implemented",
            message: "TranscriptionService.transcribeFile is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
