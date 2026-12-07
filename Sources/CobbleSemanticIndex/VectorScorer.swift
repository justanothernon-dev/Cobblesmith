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
        let stored = try decodeFloat32Blob(blob, dimension: query.count)
        var result: Float = 0
        vDSP_dotpr(query, 1, stored, 1, &result, vDSP_Length(query.count))
        return Double(result)
    }

    /// The query's dot product with the normalized mean of several stored vectors of one item, such as its text
    /// and media vectors. One vector is scored as it is.
    public static func dotProduct(query: [Float], pooling blobs: [Data]) throws -> Double {
        guard blobs.count > 1 else { return try dotProduct(query: query, blob: blobs.first ?? Data()) }
        var sum = [Float](repeating: 0, count: query.count)
        for blob in blobs {
            for (index, value) in try decodeFloat32Blob(blob, dimension: query.count).enumerated() {
                sum[index] += value
            }
        }
        let pooled = l2Normalized(sum)
        var result: Float = 0
        vDSP_dotpr(query, 1, pooled, 1, &result, vDSP_Length(query.count))
        return Double(result)
    }

    /// Rescales `vector` to unit length, leaving a zero or non-finite vector as it is.
    public static func l2Normalized(_ vector: [Float]) -> [Float] {
        var squares: Float = 0
        vDSP_svesq(vector, 1, &squares, vDSP_Length(vector.count))
        let norm = squares.squareRoot()
        guard norm > 0, norm.isFinite else { return vector }
        return vector.map { $0 / norm }
    }

    static func decodeFloat32Blob(_ blob: Data, dimension: Int) throws -> [Float] {
        guard dimension > 0, blob.count == dimension * MemoryLayout<Float>.size else {
            throw SmithError(
                code: "search_index_unavailable",
                message: "A stored vector does not have the query's \(dimension) dimensions.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Run cobble search index rebuild."
            )
        }
        // Copied into aligned storage; every supported Mac is little-endian, matching the stored bytes.
        var stored = [Float](repeating: 0, count: dimension)
        _ = stored.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        return stored
    }
}
