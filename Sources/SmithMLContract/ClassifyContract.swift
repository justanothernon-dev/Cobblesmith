import Foundation
import SmithCore

public enum ClassifySchemaKind: String, Codable, Sendable, CaseIterable {
    case choice
    case noul
    case score
}

public struct ClassifyResult: Codable, Sendable, Equatable {
    public let kind: ClassifySchemaKind
    public let winner: String?
    public let probability: Double?
    public let probabilities: [String: Double]
    public let bucket: String
    public let modelRevision: String

    public init(
        kind: ClassifySchemaKind,
        winner: String? = nil,
        probability: Double? = nil,
        probabilities: [String: Double],
        bucket: String,
        modelRevision: String
    ) {
        self.kind = kind
        self.winner = winner
        self.probability = probability
        self.probabilities = probabilities
        self.bucket = bucket
        self.modelRevision = modelRevision
    }
}
