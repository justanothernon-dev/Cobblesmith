import Foundation
import FoundationModels
import ImageIO
import SmithCore

/// Answers a classification question with the Apple Intelligence model built into macOS. Output is
/// constrained to the option keys, and the model reports no probabilities.
public struct AppleFoundationClassifyEngine: Sendable {
    /// One constrained question for the model: it must answer with one of `choices`.
    package struct Query: Sendable, Equatable {
        package let instructions: String
        package let text: String
        package let imageURL: URL?
        package let choices: [String]
    }

    package typealias Respond = @Sendable (Query) async throws -> String

    private let respond: Respond

    public init() {
        respond = Self.askSystemModel
    }

    package init(respond: @escaping Respond) {
        self.respond = respond
    }

    public func classify(
        options: ClassifyOptionSet, question: String?, text: String, imageURL: URL?
    ) async throws -> ClassifyResult {
        if let imageURL { try Self.checkImage(imageURL) }
        let query = Self.query(options: options, question: question, text: text, imageURL: imageURL)
        let winner: String
        do {
            winner = try await respond(query)
        } catch {
            try Task.checkCancellation()
            throw Self.mapped(error)
        }
        guard query.choices.contains(winner) else {
            throw Self.unavailable("The Apple model answered outside the given options.")
        }
        return ClassifyResult(kind: options.kind, engine: .apple, winner: winner)
    }

    /// Classifies the lines one at a time, in order. A line that fails keeps its error; cancellation stops all.
    public func classify(
        _ lines: [ClassifyBatchLine], relativeTo directory: String
    ) async throws -> [ClassifyBatchResultItem] {
        var results: [ClassifyBatchResultItem] = []
        for line in lines {
            try Task.checkCancellation()
            do {
                let item = try line.item.get()
                let imageURL = item.imagePath.map {
                    URL(fileURLWithPath: SmithPaths.resolvePath($0, relativeTo: directory))
                }
                let result = try await classify(
                    options: item.options, question: item.question, text: item.text, imageURL: imageURL
                )
                results.append(ClassifyBatchResultItem(id: line.id, result: result))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                results.append(ClassifyBatchResultItem(id: line.id, error: error))
            }
        }
        return results
    }

    static func query(options: ClassifyOptionSet, question: String?, text: String, imageURL: URL?) -> Query {
        var instructions = ["Classify the input. Answer with exactly one of the options."]
        switch options.kind {
        case .choice: break
        case .noul: instructions.append("This is a yes-or-no question.")
        case .score: instructions.append("The options are ordered levels, lowest first.")
        }
        if let question, !question.isEmpty { instructions.append("Question: \(question)") }
        instructions.append("Options:")
        instructions += options.options.map { option in
            option.description.map { "- \(option.key): \($0)" } ?? "- \(option.key)"
        }
        return Query(
            instructions: instructions.joined(separator: "\n"), text: text, imageURL: imageURL,
            choices: options.optionKeys
        )
    }

    static func schema(choices: [String]) throws -> GenerationSchema {
        try GenerationSchema(root: DynamicGenerationSchema(name: "Choice", anyOf: choices), dependencies: [])
    }

    /// Translates a model failure. Cancellation and errors about the caller's input pass through.
    static func mapped(_ error: any Error) -> any Error {
        if error is CancellationError || error is SmithError { return error }
        switch error as? LanguageModelError {
        case .contextSizeExceeded:
            return SmithError(
                code: "input_too_long",
                message: "The input is too long for the Apple model.",
                exitCode: .usageError,
                remediation: "Shorten the input, or use --engine d3."
            )
        case .guardrailViolation, .refusal:
            return SmithError(
                code: "classification_refused",
                message: "The Apple model declined to classify this input.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Use --engine d3."
            )
        default:
            return unavailable("The Apple model could not answer: \(error.localizedDescription)")
        }
    }

    private static func unavailable(_ message: String) -> SmithError {
        SmithError(
            code: "apple_foundation_model_unavailable",
            message: message,
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Turn on Apple Intelligence in System Settings, or use --engine d3."
        )
    }

    private static func checkImage(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw SmithError(
                code: "image_unreadable", message: "Could not read an image at \(url.path).", exitCode: .usageError
            )
        }
    }

    private static func askSystemModel(_ query: Query) async throws -> String {
        let model = SystemLanguageModel.default
        guard model.isAvailable else {
            throw unavailable("The Apple model is not available on this Mac.")
        }
        let session = LanguageModelSession(model: model, instructions: query.instructions)
        let response = try await session.respond(schema: try schema(choices: query.choices)) {
            query.text.isEmpty ? "Classify the attached image." : query.text
            if let imageURL = query.imageURL { Attachment(imageURL: imageURL) }
        }
        return try response.content.value(String.self)
    }
}
