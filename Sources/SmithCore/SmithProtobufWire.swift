import Foundation

/// Why a protobuf payload could not be read.
public enum SmithProtobufWireError: Error, Sendable, Equatable {
    case truncated
    case malformedVarint
    case unsupportedWireType(UInt8)
    case depthExceeded
}

/// One decoded protobuf field value, keyed by its wire type.
public enum SmithProtobufWireValue: Sendable, Equatable {
    /// Wire type `0`.
    case varint(UInt64)
    /// Wire type `1`.
    case fixed64(UInt64)
    /// Wire type `2`: a string, bytes, or an embedded message.
    case lengthDelimited(Data)
    /// Wire type `5`.
    case fixed32(UInt32)

    public var unsigned: UInt64? {
        if case .varint(let value) = self { return value }
        return nil
    }

    public var signed: Int64? { unsigned.map { Int64(bitPattern: $0) } }

    public var bytes: Data? {
        if case .lengthDelimited(let value) = self { return value }
        return nil
    }

    public var string: String? { bytes.flatMap { String(bytes: $0, encoding: .utf8) } }
}

public struct SmithProtobufWireField: Sendable, Equatable {
    public let number: Int
    public let value: SmithProtobufWireValue
}

/// Bounded, zero-dependency protobuf wire reader. The caller matches the field numbers it knows and ignores
/// the rest, so unknown fields are skipped. Every read is checked against the slice, and embedded messages
/// are refused beyond `maxDepth`.
public struct SmithProtobufWireReader: Sendable {
    public let maxDepth: Int
    public let depth: Int
    private let data: Data
    private var offset: Data.Index

    public init(data: Data, maxDepth: Int = 8) {
        self.init(data: data, maxDepth: maxDepth, depth: 0)
    }

    private init(data: Data, maxDepth: Int, depth: Int) {
        self.data = data
        self.maxDepth = maxDepth
        self.depth = depth
        offset = data.startIndex
    }

    /// A reader over an embedded message, one level deeper than this one.
    public func nested(_ payload: Data) throws -> SmithProtobufWireReader {
        guard depth < maxDepth else { throw SmithProtobufWireError.depthExceeded }
        return SmithProtobufWireReader(data: payload, maxDepth: maxDepth, depth: depth + 1)
    }

    /// The next field, or `nil` at the end of the message.
    public mutating func nextField() throws -> SmithProtobufWireField? {
        guard offset < data.endIndex else { return nil }
        let key = try readVarint()
        let number = key >> 3
        guard number > 0, number <= UInt64(Int32.max) else { throw SmithProtobufWireError.malformedVarint }
        let value: SmithProtobufWireValue
        switch UInt8(key & 7) {
        case 0: value = .varint(try readVarint())
        case 1: value = .fixed64(try readFixed(byteCount: 8))
        case 2:
            let length = try readVarint()
            guard length <= UInt64(data.endIndex - offset) else { throw SmithProtobufWireError.truncated }
            let end = offset + Int(length)
            value = .lengthDelimited(data[offset..<end])
            offset = end
        case 5: value = .fixed32(UInt32(try readFixed(byteCount: 4)))
        case let wireType: throw SmithProtobufWireError.unsupportedWireType(wireType)
        }
        return SmithProtobufWireField(number: Int(number), value: value)
    }

    /// Visits every remaining field of the message.
    public mutating func forEachField(_ visit: (SmithProtobufWireField) throws -> Void) throws {
        while let field = try nextField() { try visit(field) }
    }

    private mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64 {
            guard offset < data.endIndex else { throw SmithProtobufWireError.truncated }
            let byte = data[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw SmithProtobufWireError.malformedVarint
    }

    private mutating func readFixed(byteCount: Int) throws -> UInt64 {
        guard data.endIndex - offset >= byteCount else { throw SmithProtobufWireError.truncated }
        var result: UInt64 = 0
        for index in 0..<byteCount {
            result |= UInt64(data[offset + index]) << UInt64(8 * index)
        }
        offset += byteCount
        return result
    }
}
