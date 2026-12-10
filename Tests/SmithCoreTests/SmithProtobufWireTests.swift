import Foundation
import SmithCore
import Testing

struct SmithProtobufWireTests {
    @Test func readsFourWireTypes() throws {
        let bytes: [UInt8] = [
            0x08, 0xAC, 0x02, 0x11, 1, 1, 1, 1, 1, 1, 1, 1,
            0x1A, 4, 116, 101, 120, 116, 0x25, 4, 3, 2, 1
        ]
        var reader = SmithProtobufWireReader(data: Data(bytes))
        var fields: [SmithProtobufWireField] = []
        try reader.forEachField { fields.append($0) }
        #expect(fields.map(\.number) == [1, 2, 3, 4])
        #expect(fields.map(\.value) == [
            .varint(300), .fixed64(0x0101_0101_0101_0101), .lengthDelimited(Data("text".utf8)), .fixed32(0x0102_0304)
        ])
    }

    @Test func rejectsMalformedFields() {
        let cases: [([UInt8], SmithProtobufWireError)] = [
            ([0x1A, 5, 1], .truncated), ([0x08], .truncated), ([0x0B], .unsupportedWireType(3)),
            ([0x08] + Array(repeating: 0xFF, count: 11), .malformedVarint),
            ([0], .malformedVarint), ([0x11, 1], .truncated), ([0x25, 1], .truncated)
        ]
        for (bytes, error) in cases {
            var reader = SmithProtobufWireReader(data: Data(bytes))
            #expect(throws: error) { try reader.forEachField { _ in } }
        }
    }

    @Test func refusesNinthNestedMessage() throws {
        let bytes: [UInt8] = [10, 16, 10, 14, 10, 12, 10, 10, 10, 8, 10, 6, 10, 4, 10, 2, 10, 0]
        var reader = SmithProtobufWireReader(data: Data(bytes))
        #expect(reader.maxDepth == 8)
        #expect(throws: SmithProtobufWireError.depthExceeded) {
            while let payload = try reader.nextField()?.value.bytes { reader = try reader.nested(payload) }
        }
        #expect(reader.depth == 8)
    }
}
