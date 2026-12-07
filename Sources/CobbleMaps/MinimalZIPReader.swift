import Compression
import Foundation
import SmithCore

/// Reads stored and deflated entries from a standard ZIP archive held in memory, streaming each entry in
/// 64 KiB chunks so decompressed size is capped by bytes actually produced instead of by declared sizes.
/// ZIP64, encrypted entries, other compression methods, and unsafe entry paths refuse the whole archive.
struct MinimalZIPReader {
    struct Entry: Equatable {
        let method: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    static let chunkSize = 64 * 1024
    private static let malformed = MapsTransitError.malformed

    let entries: [String: Entry]
    private let bytes: [UInt8]

    init(data: Data) throws {
        bytes = [UInt8](data)
        entries = try Self.centralDirectory(bytes)
    }

    /// Streams the decompressed bytes of `name` to `consume`. Returns `false` when the archive has no such
    /// entry. Throws `upstream_response_too_large` once more than `maxBytes` have been produced, and
    /// `maps_unavailable` when the entry is malformed or fails its CRC-32.
    func stream(_ name: String, maxBytes: Int, consume: (UnsafeBufferPointer<UInt8>) throws -> Void) throws
        -> Bool {
        guard let entry = entries[name] else { return false }
        let header = entry.localHeaderOffset
        guard header + 30 <= bytes.count, Self.read32(bytes, header) == 0x0403_4B50 else { throw Self.malformed }
        let start = header + 30 + Int(Self.read16(bytes, header + 26)) + Int(Self.read16(bytes, header + 28))
        guard start <= bytes.count, entry.compressedSize <= bytes.count - start else { throw Self.malformed }
        var checksum = CRC32()
        var produced = 0
        try bytes.withUnsafeBufferPointer { archive in
            let source = UnsafeBufferPointer(rebasing: archive[start..<(start + entry.compressedSize)])
            try Self.decode(source, deflated: entry.method == 8) { chunk in
                produced += chunk.count
                guard produced <= maxBytes else { throw MapsTransitError.tooLarge }
                checksum.update(chunk)
                try consume(chunk)
            }
        }
        guard produced == entry.uncompressedSize, checksum.value == entry.crc32 else { throw Self.malformed }
        return true
    }

    func contents(of name: String, maxBytes: Int) throws -> Data? {
        var data = Data()
        return try stream(name, maxBytes: maxBytes) { data.append($0) } ? data : nil
    }

    private static func decode(
        _ source: UnsafeBufferPointer<UInt8>, deflated: Bool, emit: (UnsafeBufferPointer<UInt8>) throws -> Void
    ) throws {
        guard deflated else {
            var offset = 0
            while offset < source.count {
                let end = min(offset + chunkSize, source.count)
                try emit(UnsafeBufferPointer(rebasing: source[offset..<end]))
                offset = end
            }
            return
        }
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw malformed }
        defer { compression_stream_destroy(stream) }
        let buffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }
        guard let input = source.baseAddress, let output = buffer.baseAddress else {
            if source.isEmpty { return }
            throw malformed
        }
        stream.pointee.src_ptr = input
        stream.pointee.src_size = source.count
        while true {
            stream.pointee.dst_ptr = output
            stream.pointee.dst_size = chunkSize
            let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
            guard status != COMPRESSION_STATUS_ERROR else { throw malformed }
            let count = chunkSize - stream.pointee.dst_size
            if count > 0 { try emit(UnsafeBufferPointer(start: output, count: count)) }
            if status == COMPRESSION_STATUS_END { return }
            // A deflate stream that ends without its final block makes no progress once the input is spent.
            guard count > 0 || stream.pointee.src_size > 0 else { throw malformed }
        }
    }
}

extension MinimalZIPReader {
    private static func read16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func read32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(read16(bytes, offset)) | UInt32(read16(bytes, offset + 2)) << 16
    }

    /// Locates the End of Central Directory record and reads every Central Directory entry.
    private static func centralDirectory(_ bytes: [UInt8]) throws -> [String: Entry] {
        guard bytes.count >= 22 else { throw malformed }
        let earliest = max(0, bytes.count - 22 - 0xFFFF)
        guard
            let record = stride(from: bytes.count - 22, through: earliest, by: -1)
                .first(where: { read32(bytes, $0) == 0x0605_4B50 })
        else { throw malformed }
        let total = Int(read16(bytes, record + 10))
        let size = read32(bytes, record + 12)
        let start = read32(bytes, record + 16)
        // Saturated fields mark a ZIP64 archive; a spanned archive names a disk other than zero.
        guard read16(bytes, record + 4) == 0, read16(bytes, record + 6) == 0,
            total == Int(read16(bytes, record + 8)), total != 0xFFFF, size != .max, start != .max,
            Int(start) + Int(size) <= record
        else { throw malformed }
        var entries: [String: Entry] = [:]
        var offset = Int(start)
        for _ in 0..<total {
            guard offset + 46 <= record, read32(bytes, offset) == 0x0201_4B50 else { throw malformed }
            let nameEnd = offset + 46 + Int(read16(bytes, offset + 28))
            let next = nameEnd + Int(read16(bytes, offset + 30)) + Int(read16(bytes, offset + 32))
            guard next <= record, let name = String(bytes: bytes[(offset + 46)..<nameEnd], encoding: .utf8)
            else { throw malformed }
            entries[name] = try entry(bytes, at: offset, name: name)
            offset = next
        }
        return entries
    }

    private static func entry(_ bytes: [UInt8], at offset: Int, name: String) throws -> Entry {
        let flags = read16(bytes, offset + 8)
        let method = read16(bytes, offset + 10)
        let compressed = read32(bytes, offset + 20)
        let uncompressed = read32(bytes, offset + 24)
        let local = read32(bytes, offset + 42)
        let unsafeName = name.isEmpty || name.hasPrefix("/") || name.contains("\0") || name.contains("\\")
            || name.split(separator: "/", omittingEmptySubsequences: false).contains("..")
        // Bit 0 marks encryption. Bit 3 defers sizes to a data descriptor, so only these Central Directory
        // sizes are trusted.
        guard !unsafeName, flags & 1 == 0, method == 0 || method == 8,
            compressed != .max, uncompressed != .max, local != .max
        else { throw malformed }
        return Entry(
            method: method, crc32: read32(bytes, offset + 16), compressedSize: Int(compressed),
            uncompressedSize: Int(uncompressed), localHeaderOffset: Int(local))
    }
}

/// CRC-32 (IEEE 802.3), the checksum ZIP stores for each entry.
struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private var state: UInt32 = .max

    var value: UInt32 { ~state }

    mutating func update(_ chunk: UnsafeBufferPointer<UInt8>) {
        var current = state
        for byte in chunk { current = Self.table[Int((current ^ UInt32(byte)) & 0xFF)] ^ (current >> 8) }
        state = current
    }
}

/// Streaming RFC 4180 reader that selects columns by header name and materializes only those columns.
/// Quoted fields may contain commas, doubled quotes, and line breaks; rows may end in `\n` or `\r\n`.
struct GTFSCSVReader {
    private let wanted: [String]
    private var slots: [Int: Int]?
    private var header: [String] = []
    private var values: [[UInt8]]
    private var field: [UInt8] = []
    private var column = 0
    private var quoted = false
    private var quotePending = false
    private var rowHasContent = false

    /// `columns` names the header columns to read. A column missing from the file yields empty strings.
    init(columns: [String]) {
        wanted = columns
        values = Array(repeating: [], count: columns.count)
    }

    /// Returns `true` when the header row was read and included every column in `required`.
    func hasColumns(_ required: [String]) -> Bool {
        guard let slots else { return false }
        let present = Set(slots.values)
        return required.allSatisfy { name in
            wanted.firstIndex(of: name).map(present.contains) ?? false
        }
    }

    mutating func feed(_ chunk: UnsafeBufferPointer<UInt8>, row: ([String]) throws -> Void) rethrows {
        for byte in chunk { try consume(byte, row: row) }
    }

    /// Flushes a final row that has no trailing line break.
    mutating func finish(row: ([String]) throws -> Void) rethrows {
        quoted = false
        if rowHasContent || column > 0 { try endRow(row) }
    }

    /// Handles a byte inside a quoted field. Returns `false` when the byte closed the quotes and still
    /// needs ordinary handling.
    private mutating func consumeQuoted(_ byte: UInt8) -> Bool {
        let isQuote = byte == UInt8(ascii: "\"")
        if quotePending {
            quotePending = false
            guard isQuote else {
                quoted = false
                return false
            }
            field.append(byte)
        } else if isQuote {
            quotePending = true
        } else {
            field.append(byte)
        }
        return true
    }

    private mutating func consume(_ byte: UInt8, row: ([String]) throws -> Void) rethrows {
        if quoted, consumeQuoted(byte) { return }
        switch byte {
        case UInt8(ascii: "\""): if field.isEmpty { quoted = true } else { field.append(byte) }
        case UInt8(ascii: ","): endField()
        case UInt8(ascii: "\n"): try endRow(row)
        case UInt8(ascii: "\r"): break
        default: field.append(byte)
        }
        if byte != UInt8(ascii: "\n") && byte != UInt8(ascii: "\r") { rowHasContent = true }
    }

    private mutating func endField() {
        if let slots {
            if let slot = slots[column] { values[slot] = field }
        } else {
            header.append(Self.text(field))
        }
        field.removeAll(keepingCapacity: true)
        column += 1
    }

    private mutating func endRow(_ row: ([String]) throws -> Void) rethrows {
        let blank = !rowHasContent
        endField()
        column = 0
        rowHasContent = false
        quotePending = false
        guard !blank else { return }
        guard slots != nil else {
            // A UTF-8 byte order mark can precede the first header name.
            let names = header.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF} ")) }
            slots = Dictionary(
                wanted.enumerated().compactMap { slot, name in names.firstIndex(of: name).map { ($0, slot) } },
                uniquingKeysWith: { first, _ in first })
            return
        }
        try row(values.map(Self.text))
        for index in values.indices { values[index].removeAll(keepingCapacity: true) }
    }

    private static func text(_ bytes: [UInt8]) -> String {
        (String(bytes: bytes, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespaces)
    }
}
