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
