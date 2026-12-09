// Protocol Buffers message accessors adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: eager field list over the shared wire reader and typed decoding errors.

import Foundation
import SmithCore

/// One decoded Protocol Buffers message: its fields in stored order, read by field number.
struct NotesProtoMessage: Sendable {
    let fields: [SmithProtobufWireField]

    init(_ data: Data) throws {
        var reader = SmithProtobufWireReader(data: data)
        var fields: [SmithProtobufWireField] = []
        do {
            try reader.forEachField { fields.append($0) }
        } catch {
            throw NotesDecodingError.malformedProtobuf
        }
        self.fields = fields
    }

    func contains(_ number: Int) -> Bool {
        fields.contains { $0.number == number }
    }

    func integer(_ number: Int) -> Int? {
        for field in fields where field.number == number {
            if let raw = field.value.unsigned { return Int(truncatingIfNeeded: raw) }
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
            field.number == number ? field.value.bytes.map { Data($0) } : nil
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
