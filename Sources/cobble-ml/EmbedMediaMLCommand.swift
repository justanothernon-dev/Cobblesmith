import ArgumentParser
import CobbleMLRuntime
import Darwin
import Foundation
import SmithCore
import SmithMLContract

/// Embeds recordings or images with the EmbeddingGemma 2 Audio or Vision encoder for `cobble`. Every vector
/// comes back under the text model's ID, so a text query ranks media in the same space.
struct EmbedMediaML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "embed-media",
        abstract: "Embed audio or image files into the EmbeddingGemma 2 text vector space.",
        discussion: #"""
        Pass --modality and file paths, or pipe a JSON object such as \#
        {"modality":"image","paths":["a.jpg"],"visionBudget":"fast"}.
        """#,
        shouldDisplay: false
    )

    @Option(help: "What the files hold: audio or image.")
    var modality: EmbedMediaModality?

    @Option(help: "Image detail: fast, balanced, or detailed. Defaults to fast.")
    var visionBudget: EmbedMediaVisionBudget?

    @Flag(help: "Use only models already on disk and disable downloads.")
    var offline = false

    @Argument(help: "Media files to embed, in order.")
    var paths: [String] = []

    func rendered() async throws -> PermissionHostOneShotResult {
        let request = try paths.isEmpty ? Self.requestFromStandardInput() : EmbedMediaRequest(
            modality: try requiredModality(), paths: paths, visionBudget: visionBudget
        ).validated()
        let logger = CobbleMLRuntime.logger("embed-media")
        logger.info(
            "Embedding \(request.paths.count, privacy: .public) \(request.modality.rawValue, privacy: .public) file(s)"
        )
        let batch = try await EmbeddingGemma2MediaService(cache: .live(), offline: offline).embed(request)
        return try SmithRenderer.renderSingleton(batch)
    }

    private func requiredModality() throws -> EmbedMediaModality {
        guard let modality else {
            throw SmithError(
                code: "invalid_embed_media_request",
                message: "Pass --modality audio or --modality image with the files to embed.",
                exitCode: .usageError
            )
        }
        return modality
    }

    /// Reads the request a caller piped in. A terminal on stdin means nothing was piped.
    private static func requestFromStandardInput() throws -> EmbedMediaRequest {
        let data = isatty(STDIN_FILENO) == 0 ? FileHandle.standardInput.readDataToEndOfFile() : Data()
        return try EmbedMediaRequest.decode(data.isEmpty ? Data("{}".utf8) : data)
    }
}
