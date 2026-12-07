import ArgumentParser
import Foundation
import SmithCore

/// What `cobble-ml embed-media` embeds: recordings or still images.
public enum EmbedMediaModality: String, Codable, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
    case audio
    case image
}

/// How many soft tokens the EmbeddingGemma 2 Vision encoder keeps per image: more keeps more detail and costs
/// more time.
public enum EmbedMediaVisionBudget: String, Codable, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
    case fast
    case balanced
    case detailed
}

/// What `cobble-ml embed-media` reads on stdin: one modality and the media files to embed, in order.
public struct EmbedMediaRequest: Codable, Sendable, Equatable {
    public let modality: EmbedMediaModality
    public let paths: [String]
    public let visionBudget: EmbedMediaVisionBudget?

    public init(modality: EmbedMediaModality, paths: [String], visionBudget: EmbedMediaVisionBudget? = nil) {
        self.modality = modality
        self.paths = paths
        self.visionBudget = visionBudget
    }

    /// Decodes a `{"modality": "image", "paths": [...]}` document and rejects an empty batch.
    public static func decode(_ data: Data) throws -> EmbedMediaRequest {
        guard let request = try? JSONDecoder().decode(EmbedMediaRequest.self, from: data) else {
            throw invalid("Expected a JSON object with modality and a paths array of strings on stdin.")
        }
        return try request.validated()
    }

    public func validated() throws -> EmbedMediaRequest {
        guard !paths.isEmpty else { throw Self.invalid("Pass at least one media file to embed.") }
        if visionBudget != nil, modality != .image {
            throw Self.invalid("--vision-budget applies only to --modality image.")
        }
        return self
    }

    /// The `cobble-ml embed-media` arguments that carry this request.
    public func arguments(offline: Bool = false) -> [String] {
        ["embed-media", "--modality", modality.rawValue]
            + (visionBudget.map { ["--vision-budget", $0.rawValue] } ?? [])
            + (offline ? ["--offline"] : [])
            + ["--"] + paths
    }

    private static func invalid(_ message: String) -> SmithError {
        SmithError(
            code: "invalid_embed_media_request",
            message: message,
            exitCode: .usageError,
            hint: #"Pass --modality audio|image and file paths, or pipe {"modality":"image","paths":["a.jpg"]}."#
        )
    }
}
