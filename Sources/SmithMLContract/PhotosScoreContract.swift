import ArgumentParser
import CryptoKit
import Foundation
import SmithCore

public struct PhotoLabelScoreItem: Codable, Sendable, Equatable {
    public let mediaAssetId: String
    public let label: String
    public let score: Double
    public let degraded: Bool?
    public let modelRevision: String
    public let labelSetHash: String

    public init(
        mediaAssetId: String,
        label: String,
        score: Double,
        degraded: Bool? = nil,
        modelRevision: String,
        labelSetHash: String
    ) {
        self.mediaAssetId = mediaAssetId
        self.label = label
        self.score = score
        self.degraded = degraded == true ? true : nil
        self.modelRevision = modelRevision
        self.labelSetHash = labelSetHash
    }

    /// SHA-256 hex digest of sorted, trimmed, lowercased non-empty labels joined by `","`.
    public static func computeLabelSetHash(labels: [String]) -> String {
        let normalized = Array(Set(
            labels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )).sorted().joined(separator: ",")
        return SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct PhotoPreviewScoreInput: Codable, Sendable, Equatable {
    public let mediaAssetId: String
    public let previewPath: String
    public let degraded: Bool

    public init(mediaAssetId: String, previewPath: String, degraded: Bool = false) {
        self.mediaAssetId = mediaAssetId
        self.previewPath = previewPath
        self.degraded = degraded
    }
}

/// Normalizes a caller's label list: trims each label, drops empty ones, and keeps the first spelling of
/// labels that differ only by case, in the caller's order.
public enum PhotoScoreLabels {
    public static func normalized(_ labels: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for label in labels {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Splits a `--labels` value on commas and normalizes it.
    public static func parse(csv: String) -> [String] {
        normalized(csv.split(separator: ",", omittingEmptySubsequences: false).map(String.init))
    }
}

/// The scoring flags `cobble photos score` and `cobble-ml score-photos` share, so the two never drift.
public struct PhotosScoreContractOptions: ParsableArguments {
    @Option(help: "Comma-separated labels to score each Media Asset against, such as receipt,whiteboard,blurry.")
    public var labels: String

    @Option(help: "Emit only scores at or above this value, between 0 and 1 (default 0 emits every score).")
    public var threshold: Double = 0.0

    @Flag(help: "Use only a SigLIP 2 model already on disk and disable downloads.")
    public var offline = false

    public init() {}

    /// The trimmed, deduplicated labels in the caller's order.
    public var labelList: [String] { PhotoScoreLabels.parse(csv: labels) }

    public func validate() throws {
        guard !labelList.isEmpty else { throw ValidationError("--labels needs at least one non-empty label.") }
        guard threshold.isFinite, (0.0...1.0).contains(threshold) else {
            throw ValidationError("--threshold must be between 0 and 1.")
        }
    }

    /// These flags as `cobble-ml score-photos` arguments.
    public var forwardedArguments: [String] {
        var arguments = ["--labels", labelList.joined(separator: ","), "--threshold", String(threshold)]
        if offline { arguments.append("--offline") }
        return arguments
    }
}

/// One batch's Label Scores. `cobble-ml score-photos --stream` writes it as a single JSON line per request.
public struct PhotosScoreBatchReply: Codable, Sendable, Equatable {
    public let results: [PhotoLabelScoreItem]

    public init(results: [PhotoLabelScoreItem]) {
        self.results = results
    }
}

/// One batch of previews to score: the file `cobble-ml score-photos --inputs` reads, and the single JSON
/// line `cobble` writes per batch to `cobble-ml score-photos --stream`.
public struct PhotosScoreRequest: Codable, Sendable, Equatable {
    public let inputs: [PhotoPreviewScoreInput]

    public init(inputs: [PhotoPreviewScoreInput]) {
        self.inputs = inputs
    }

    public static func decode(contentsOf url: URL) throws -> PhotosScoreRequest {
        guard let data = try? Data(contentsOf: url),
              let request = try? JSONDecoder().decode(PhotosScoreRequest.self, from: data) else {
            throw SmithError(
                code: "invalid_score_request",
                message: "Expected a JSON object with an inputs array of preview files at \(url.path).",
                exitCode: .usageError
            )
        }
        return request
    }
}
