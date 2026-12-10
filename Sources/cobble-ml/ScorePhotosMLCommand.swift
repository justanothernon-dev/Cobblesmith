import ArgumentParser
import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract

/// Scores exported previews with SigLIP 2 Base-256 on the GPU for `cobble photos score`: one batch from
/// `--inputs`, or with `--stream` every batch `cobble` sends on stdin with the model loaded once.
/// It reads only the preview files `cobble` lists; it has no Photo Library access and writes nothing.
struct ScorePhotosML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "score-photos",
        abstract: "Score exported Media Asset previews against labels with SigLIP 2 and print Label Scores.",
        discussion: """
        With --stream, each stdin line is one batch such as {"inputs":[...]} and each stdout line is its \
        {"results":[...]}. A failed batch prints one {"error":{...}} line and ends the stream.
        """
    )

    @OptionGroup var contract: PhotosScoreContractOptions

    @Option(help: "JSON file listing the previews to score, as written by cobble photos score.")
    var inputs: String?

    @Flag(help: "Keep the model loaded and score one JSON batch per stdin line until stdin closes.")
    var stream = false

    func validate() throws {
        if stream, inputs != nil { throw ValidationError("Pass either --stream or --inputs, not both.") }
        if !stream, inputs == nil { throw ValidationError("Pass --inputs, or --stream to read batches from stdin.") }
    }

    func rendered() async throws -> PermissionHostOneShotResult {
        let logger = CobbleMLRuntime.logger("score-photos")
        let signposter = CobbleMLRuntime.signposter("score-photos")
        let interval = signposter.beginInterval("score-photos")
        defer { signposter.endInterval("score-photos", interval) }
        let labels = contract.labelList
        let scorer = SigLIP2PhotoScorer.live(cache: .live(), offline: contract.offline)
        guard let inputs else {
            logger.info("Streaming preview batches, \(labels.count, privacy: .public) label(s)")
            return try await streamed(scorer: scorer, labels: labels)
        }
        let request = try PhotosScoreRequest.decode(contentsOf: URL(fileURLWithPath: inputs))
        logger.info(
            "Scoring \(request.inputs.count, privacy: .public) preview(s), \(labels.count, privacy: .public) label(s)"
        )
        let items = try await scorer.score(inputs: request.inputs, labels: labels, threshold: contract.threshold)
        logger.info("Emitted \(items.count, privacy: .public) Label Score(s)")
        return try SmithRenderer.renderList(SmithPage(results: items))
    }

    /// Loads the model before reading stdin, so a model that cannot load fails like the one-shot command.
    /// Once batches flow, a failure becomes a single-line error reply and this command's exit code.
    private func streamed(scorer: SigLIP2PhotoScorer, labels: [String]) async throws -> PermissionHostOneShotResult {
        let session = try await scorer.session(labels: labels, threshold: contract.threshold)
        do {
            try await session.serve(
                nextLine: { readLine(strippingNewline: true) },
                write: { try FileHandle.standardOutput.write(contentsOf: $0) }
            )
            return PermissionHostOneShotResult(exitCode: SmithExitCode.success.rawValue)
        } catch {
            let failure = SmithRenderer.renderError(error)
            return PermissionHostOneShotResult(
                exitCode: failure.exitCode, stdout: Self.singleLine(failure.stdout), stderr: failure.stderr
            )
        }
    }

    private static func singleLine(_ json: Data) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: json),
              let compact = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return json
        }
        return compact + Data("\n".utf8)
    }
}
