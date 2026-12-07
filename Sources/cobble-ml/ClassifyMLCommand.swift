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
        let text = try contract.text ?? contract.textFile.map(Self.readText) ?? ""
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

    private static func readText(_ path: String) throws -> String {
        guard let text = try? String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) else {
            throw SmithError(
                code: "text_file_unreadable",
                message: "Could not read UTF-8 text from \(path).",
                exitCode: .usageError
            )
        }
        return text
    }
}
