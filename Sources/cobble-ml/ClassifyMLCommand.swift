import ArgumentParser
import CobbleMLRuntime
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
        if let jsonl = contract.jsonl { return try await renderedBatch(from: jsonl) }
        let options = try contract.optionSet()
        let text = try contract.text ?? contract.textFile.map(readUTF8TextFile(atPath:)) ?? ""
        let imageURL = contract.image.map { URL(fileURLWithPath: $0) }
        let idleTimeout = try D3DynamicBucketRuntime.idleTimeout(configuredIn: SmithConfigLoader.load())
        let logger = CobbleMLRuntime.logger("classify")
        let signposter = CobbleMLRuntime.signposter("classify")
        let interval = signposter.beginInterval("classify")
        defer { signposter.endInterval("classify", interval) }

        let classifier = try await D3MiniClassifier.load(
            cache: .live(), offline: contract.offline, idleTimeout: idleTimeout
        )
        let result = try await classifier.classify(D3ClassifyRequest(
            options: options, question: contract.question, text: text, imageURL: imageURL
        ))
        logger.info("Classified on bucket \(result.bucket ?? "none", privacy: .public)")
        return try SmithRenderer.renderList(SmithPage(results: [result]))
    }

    private func renderedBatch(from path: String) async throws -> PermissionHostOneShotResult {
        let lines = try ClassifyBatchInput.parse(ClassifyBatchInput.read(path: path), defaults: contract)
        // Surfaces an invalid ml.d3BucketIdleTimeout as it does for one item, then keeps every bucket for the
        // whole batch so each loads once; they all go when the process exits.
        _ = try D3DynamicBucketRuntime.idleTimeout(configuredIn: SmithConfigLoader.load())
        let signposter = CobbleMLRuntime.signposter("classify")
        let interval = signposter.beginInterval("classify-batch")
        defer { signposter.endInterval("classify-batch", interval) }

        let items = try await D3BatchClassifier.classify(
            lines, relativeTo: FileManager.default.currentDirectoryPath
        ) {
            try await D3MiniClassifier.load(
                cache: .live(), offline: contract.offline, idleTimeout: .seconds(Int64(Int32.max))
            )
        }
        CobbleMLRuntime.logger("classify").info("Classified a batch of \(items.count, privacy: .public) items")
        return try D3BatchClassifier.render(items)
    }
}
