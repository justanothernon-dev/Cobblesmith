import Accelerate
import Foundation
import SmithCore

/// Single-pass 768-d dot-product scorer backed by `Accelerate` `vDSP_dotpr`.
public enum VectorScorer {
    public static func encodeFloat32Blob(_ vector: [Float]) -> Data {
        _ = vector
        return Data()
    }

    public static func dotProduct(query: [Float], blob: Data) throws -> Double {
        _ = (query, blob)
        throw SmithError(code: "not_implemented", message: "VectorScorer.dotProduct pending Slice 5")
    }
}
