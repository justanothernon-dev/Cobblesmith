// Bounded gzip inflation adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: streaming zlib inflation with a hard decompressed-byte ceiling.

import Foundation
import zlib

/// Typed failures raised while decoding Apple Notes gzip, protobuf, and CRDT mergeable-data blobs.
enum NotesDecodingError: Error, Sendable, Equatable {
    case corruptGzip
    case decompressedTooLarge
    case malformedProtobuf
    case unrecognized
}

/// Bounded `zlib` gzip decompression helper enforcing a `64 MiB` ceiling on decompressed bytes.
public enum NotesGzip {
    public static let defaultMaxDecompressedBytes = 64 * 1_024 * 1_024

    private static let chunkSize = 64 * 1_024

    public static func gunzip(
        _ data: Data,
        maxDecompressedBytes: Int = defaultMaxDecompressedBytes
    ) throws -> Data {
        guard !data.isEmpty else { throw NotesDecodingError.corruptGzip }
        var stream = z_stream()
        // 15 window bits plus 32 lets zlib detect a gzip or zlib header.
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw NotesDecodingError.corruptGzip
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        return try data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Data in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: source.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(source.count)
            while true {
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { throw NotesDecodingError.corruptGzip }
                let produced = chunkSize - Int(stream.avail_out)
                guard output.count + produced <= maxDecompressedBytes else {
                    throw NotesDecodingError.decompressedTooLarge
                }
                output.append(contentsOf: chunk.prefix(produced))
                if status == Z_STREAM_END { return output }
            }
        }
    }

    static func isGzipped(_ data: Data) -> Bool {
        data.count >= 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    /// Inflates gzipped mergeable data and passes uncompressed protobuf through, bounding both by the same ceiling.
    static func inflateIfNeeded(
        _ data: Data,
        maxDecompressedBytes: Int = defaultMaxDecompressedBytes
    ) throws -> Data {
        if isGzipped(data) { return try gunzip(data, maxDecompressedBytes: maxDecompressedBytes) }
        guard data.count <= maxDecompressedBytes else { throw NotesDecodingError.decompressedTooLarge }
        return data
    }
}
