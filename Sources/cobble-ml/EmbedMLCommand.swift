import ArgumentParser
import CobbleMLRuntime
import Darwin
import Foundation
import os
import SmithCore
import SmithMLContract

/// Embeds texts with EmbeddingGemma 2 Text for `cobble`. Each string reaches the tokenizer exactly as
/// given; the caller adds any task prefix it wants.
struct EmbedML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "embed",
        abstract: "Embed texts with EmbeddingGemma 2 Text and print one vector per text.",
        discussion: #"Pass --text once per string, or pipe a JSON object such as {"texts":["first","second"]}."#
    )

    @Option(
        name: .long, parsing: .unconditionalSingleValue,
        help: "Text to embed exactly as given. Repeat for a batch."
    )
    var text: [String] = []

    @Flag(help: "Use only a model already on disk and disable downloads.")
    var offline = false

    func rendered() async throws -> PermissionHostOneShotResult {
        let request = try text.isEmpty ? Self.requestFromStandardInput() : EmbedRequest(texts: text).validated()
        let logger = CobbleMLRuntime.logger("embed")
        let signposter = CobbleMLRuntime.signposter("embed")
        let interval = signposter.beginInterval("embed")
        defer { signposter.endInterval("embed", interval) }
        logger.info("Embedding \(request.texts.count, privacy: .public) text(s)")

        let service = TextEmbeddingService.embeddingGemma2Text(cache: .live(), offline: offline)
        let batch = try await service.embed(texts: request.texts)
        logger.info("Embedded with \(batch.promptTokens, privacy: .public) prompt tokens")
        return try SmithRenderer.renderSingleton(batch)
    }

    /// Reads the request a caller piped in. A terminal on stdin means nothing was piped.
    private static func requestFromStandardInput() throws -> EmbedRequest {
        guard isatty(STDIN_FILENO) == 0 else { return try EmbedRequest(texts: []).validated() }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else { return try EmbedRequest(texts: []).validated() }
        return try EmbedRequest.decode(data)
    }
}
