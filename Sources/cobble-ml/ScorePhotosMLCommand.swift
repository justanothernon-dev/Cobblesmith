import ArgumentParser
import CobbleMLModels
import Foundation
import SmithCore
import SmithMLContract

/// Scores one batch of exported previews with SigLIP 2 Base-256 on the GPU for `cobble photos score`.
/// It reads only the preview files `cobble` lists; it has no Photo Library access and writes nothing.
struct ScorePhotosML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "score-photos",
        abstract: "Score exported Media Asset previews against labels with SigLIP 2 and print Label Scores."
    )

    @OptionGroup var contract: PhotosScoreContractOptions

    @Option(help: "JSON file listing the previews to score, as written by cobble photos score.")
    var inputs: String

    func rendered() async throws -> PermissionHostOneShotResult {
        let request = try PhotosScoreRequest.decode(contentsOf: URL(fileURLWithPath: inputs))
        let logger = MLRuntimeLog.logger("score-photos")
        let signposter = MLRuntimeLog.signposter("score-photos")
        let interval = signposter.beginInterval("score-photos")
        defer { signposter.endInterval("score-photos", interval) }
        let labels = contract.labelList
        logger.info(
            "Scoring \(request.inputs.count, privacy: .public) preview(s), \(labels.count, privacy: .public) label(s)"
        )

        let scorer = SigLIP2PhotoScorer.live(cache: .live(), offline: contract.offline)
        let items = try await scorer.score(inputs: request.inputs, labels: labels, threshold: contract.threshold)
        logger.info("Emitted \(items.count, privacy: .public) Label Score(s)")
        return try SmithRenderer.renderList(SmithPage(results: items))
    }
}
