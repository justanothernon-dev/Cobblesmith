import Accelerate
import Foundation
import SmithCore

/// Single-pass 768-d dot-product scorer backed by `Accelerate` `vDSP_dotpr`.
public enum VectorScorer {
    /// Little-endian `Float32` bytes, four per element.
    public static func encodeFloat32Blob(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * MemoryLayout<UInt32>.size)
        for value in vector {
            withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    public static func dotProduct(query: [Float], blob: Data) throws -> Double {
        guard !query.isEmpty, blob.count == query.count * MemoryLayout<Float>.size else {
            throw SmithError(
                code: "search_index_unavailable",
                message: "A stored vector does not have the query's \(query.count) dimensions.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble search index rebuild."
            )
        }
        // Copied into aligned storage; every supported Mac is little-endian, matching the stored bytes.
        var stored = [Float](repeating: 0, count: query.count)
        _ = stored.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        var result: Float = 0
        vDSP_dotpr(query, 1, stored, 1, &result, vDSP_Length(query.count))
        return Double(result)
    }
}
