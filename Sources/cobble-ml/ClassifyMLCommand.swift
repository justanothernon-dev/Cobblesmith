import ArgumentParser
import CobbleMLModels
import Foundation
import os
import SmithCore
import SmithMLContract

/// Classifies text, an image, or both with Decision 3.0 mini, loading only the buckets the input needs.
struct ClassifyML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "classify",
        abstract: "Classify text or an image with Decision 3.0 mini and print every option's probability."
    )

    @OptionGroup var contract: ClassifyContractOptions

    func rendered() async throws -> PermissionHostOneShotResult {
        let options = try contract.optionSet()
        let text = try contract.text ?? contract.textFile.map(readUTF8TextFile(atPath:)) ?? ""
        let imageURL = contract.image.map { URL(fileURLWithPath: $0) }
        let idleTimeout = try D3DynamicBucketRuntime.idleTimeout(configuredIn: SmithConfigLoader.load())
        let logger = MLRuntimeLog.logger("classify")
        let signposter = MLRuntimeLog.signposter("classify")
        let interval = signposter.beginInterval("classify")
        defer { signposter.endInterval("classify", interval) }

        let classifier = try await D3MiniClassifier.load(
            cache: .live(), offline: contract.offline, idleTimeout: idleTimeout
        )
        let result = try await classifier.classify(D3ClassifyRequest(
            options: options, question: contract.question, text: text, imageURL: imageURL
        ))
        logger.info("Classified on bucket \(result.bucket, privacy: .public)")
        return try SmithRenderer.renderList(SmithPage(results: [result]))
    }
}
