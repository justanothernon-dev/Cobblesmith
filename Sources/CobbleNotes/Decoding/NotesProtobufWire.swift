// Protocol Buffers wire reader adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: eager field list, strict bounds checks, and typed decoding errors.

import Foundation

/// One decoded Protocol Buffers message: its fields in stored order, read by field number.
struct NotesProtoMessage: Sendable {
    enum Value: Sendable {
        case varint(UInt64)
        case fixed64(UInt64)
        case fixed32(UInt32)
        case bytes(Data)
    }

    struct Field: Sendable {
        let number: Int
        let value: Value
    }

    let fields: [Field]

    init(_ data: Data) throws {
        var reader = NotesProtoReader(bytes: [UInt8](data))
        var fields: [Field] = []
        while !reader.isAtEnd {
            fields.append(try reader.readField())
        }
        self.fields = fields
    }

    func contains(_ number: Int) -> Bool {
        fields.contains { $0.number == number }
    }

    func integer(_ number: Int) -> Int? {
        for field in fields where field.number == number {
            if case let .varint(raw) = field.value { return Int(truncatingIfNeeded: raw) }
        }
        return nil
    }

    func double(_ number: Int) -> Double? {
        for field in fields where field.number == number {
            if case let .fixed64(raw) = field.value { return Double(bitPattern: raw) }
        }
        return nil
    }

    func allBytes(_ number: Int) -> [Data] {
        fields.compactMap { field in
            guard field.number == number, case let .bytes(data) = field.value else { return nil }
            return data
        }
    }

    func bytes(_ number: Int) -> Data? {
        allBytes(number).first
    }

    func strings(_ number: Int) -> [String] {
        allBytes(number).map { String(data: $0, encoding: .utf8) ?? "" }
    }

    func string(_ number: Int) -> String? {
        bytes(number).flatMap { String(data: $0, encoding: .utf8) }
    }

    func messages(_ number: Int) -> [NotesProtoMessage] {
        allBytes(number).compactMap { try? NotesProtoMessage($0) }
    }

    func message(_ number: Int) -> NotesProtoMessage? {
        bytes(number).flatMap { try? NotesProtoMessage($0) }
    }
}

private struct NotesProtoReader {
    let bytes: [UInt8]
    var offset = 0

    var isAtEnd: Bool { offset >= bytes.count }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while offset < bytes.count, shift < 64 {
            let byte = bytes[offset]
            offset += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw NotesDecodingError.malformedProtobuf
    }

    mutating func readFixed(byteCount: Int) throws -> UInt64 {
        guard offset + byteCount <= bytes.count else { throw NotesDecodingError.malformedProtobuf }
        var result: UInt64 = 0
        for index in 0..<byteCount {
            result |= UInt64(bytes[offset + index]) << UInt64(8 * index)
        }
        offset += byteCount
        return result
    }

    mutating func readField() throws -> NotesProtoMessage.Field {
        let key = try readVarint()
        let number = Int(truncatingIfNeeded: key >> 3)
        guard number > 0 else { throw NotesDecodingError.malformedProtobuf }
        switch key & 0x7 {
        case 0:
            return .init(number: number, value: .varint(try readVarint()))
        case 1:
            return .init(number: number, value: .fixed64(try readFixed(byteCount: 8)))
        case 2:
            let length = try readVarint()
            guard length <= UInt64(bytes.count - offset) else { throw NotesDecodingError.malformedProtobuf }
            let end = offset + Int(length)
            defer { offset = end }
            return .init(number: number, value: .bytes(Data(bytes[offset..<end])))
        case 5:
            return .init(number: number, value: .fixed32(UInt32(truncatingIfNeeded: try readFixed(byteCount: 4))))
        default:
            throw NotesDecodingError.malformedProtobuf
        }
    }
}
