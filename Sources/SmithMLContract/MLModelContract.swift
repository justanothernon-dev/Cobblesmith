import ArgumentParser
import Foundation
import SmithCore

/// A group of models `cobble ml warm --models` selects together.
public enum ModelFamily: String, Codable, Sendable, CaseIterable, ExpressibleByArgument {
    case embeddings
    case asr
    case tts
    case siglip2
    case d3Mini = "d3-mini"
    /// EmbeddingGemma 2 Audio and Vision encoders for opt-in media search; never part of a default warm.
    case embeddingsMedia = "embeddings-media"

    /// Parses a comma-separated `--models` value, keeping the caller's order and dropping repeats.
    public static func parseList(_ raw: String) throws -> [ModelFamily] {
        var families: [ModelFamily] = []
        for name in raw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
            guard let family = ModelFamily(rawValue: name) else {
                let known = allCases.map(\.rawValue).joined(separator: ", ")
                throw ValidationError("Unknown model family '\(name)'. Choose from: \(known).")
            }
            if !families.contains(family) { families.append(family) }
        }
        guard !families.isEmpty else {
            throw ValidationError("--models needs at least one model family.")
        }
        return families
    }
}

/// The flags `cobble ml warm` and `cobble-ml warm` share, so the two never drift.
public struct WarmContractOptions: ParsableArguments {
    @Option(
        help: """
        Comma-separated model families to warm: embeddings, asr, tts, siglip2, d3-mini, embeddings-media. \
        Defaults to embeddings,asr, plus tts when text-to-speech is built.
        """,
        transform: { try ModelFamily.parseList($0) }
    )
    public var models: [ModelFamily]?

    @Flag(help: "Use only models already on disk and disable downloads.")
    public var offline = false

    public init() {}

    /// These flags as `cobble-ml warm` arguments.
    public var forwardedArguments: [String] {
        var arguments: [String] = []
        if let models { arguments += ["--models", models.map(\.rawValue).joined(separator: ",")] }
        if offline { arguments.append("--offline") }
        return arguments
    }
}

/// The flat singleton `cobble ml warm` prints once every requested family is ready on disk.
public struct ModelWarmReceipt: Codable, Sendable, Equatable {
    public let warmedFamilies: [ModelFamily]
    /// Core ML model IDs whose compiled models were verified by this run.
    public let compiledBundles: [String]
    public let cacheRoot: String

    public init(warmedFamilies: [ModelFamily], compiledBundles: [String], cacheRoot: String) {
        self.warmedFamilies = warmedFamilies
        self.compiledBundles = compiledBundles
        self.cacheRoot = cacheRoot
    }
}

/// The flat singleton `cobble ml prune` prints: the model revisions it removed and the disk space freed.
public struct ModelPruneReceipt: Codable, Sendable, Equatable {
    public let removedDirectories: [String]
    public let freedBytes: Int64

    public init(removedDirectories: [String], freedBytes: Int64) {
        self.removedDirectories = removedDirectories
        self.freedBytes = freedBytes
    }
}

/// What `cobble-ml embed` reads on stdin: the strings to embed, which reach the tokenizer exactly as given.
public struct EmbedRequest: Codable, Sendable, Equatable {
    public let texts: [String]

    public init(texts: [String]) {
        self.texts = texts
    }

    /// Decodes a `{"texts": [...]}` document and rejects an empty batch.
    public static func decode(_ data: Data) throws -> EmbedRequest {
        guard let request = try? JSONDecoder().decode(EmbedRequest.self, from: data) else {
            throw SmithError(
                code: "invalid_embed_request",
                message: "Expected a JSON object with a texts array of strings on stdin.",
                exitCode: .usageError,
                hint: #"Pipe {"texts":["first","second"]} or pass --text once per string."#
            )
        }
        return try request.validated()
    }

    public func validated() throws -> EmbedRequest {
        guard !texts.isEmpty else {
            throw SmithError(
                code: "invalid_embed_request",
                message: "Pass at least one text to embed.",
                exitCode: .usageError,
                hint: #"Pipe {"texts":["first","second"]} or pass --text once per string."#
            )
        }
        return self
    }
}

/// One embedded batch: a vector per input text, in order, under the model ID that produced them.
public struct EmbeddedTextBatch: Codable, Sendable, Equatable {
    public let modelID: String
    public let vectors: [[Float]]
    /// Tokens the model read across the whole batch.
    public let promptTokens: Int
    /// Whether any text was split into overlapping windows and mean-pooled.
    public let windowed: Bool

    public init(modelID: String, vectors: [[Float]], promptTokens: Int, windowed: Bool = false) {
        self.modelID = modelID
        self.vectors = vectors
        self.promptTokens = promptTokens
        self.windowed = windowed
    }
}
