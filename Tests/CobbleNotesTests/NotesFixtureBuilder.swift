import Foundation
import SQLite3
import zlib

/// Minimal Protocol Buffers wire encoder for synthetic Apple Notes unit and SQLite WAL fixtures.
struct NotesProtoEncoder {
    var bytes: [UInt8] = []

    mutating func writeVarint(_ value: UInt64) {
        var remaining = value
        while remaining >= 0x80 {
            bytes.append(UInt8(remaining & 0x7F) | 0x80)
            remaining >>= 7
        }
        bytes.append(UInt8(remaining))
    }

    mutating func writeKey(_ field: Int, _ wireType: Int) {
        writeVarint(UInt64((field << 3) | wireType))
    }

    mutating func int(_ field: Int, _ value: Int) {
        writeKey(field, 0)
        writeVarint(UInt64(bitPattern: Int64(value)))
    }

    mutating func fixed64Double(_ field: Int, _ value: Double) {
        writeKey(field, 1)
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
    }

    mutating func rawBytes(_ field: Int, _ payload: [UInt8]) {
        writeKey(field, 2)
        writeVarint(UInt64(payload.count))
        bytes.append(contentsOf: payload)
    }

    mutating func string(_ field: Int, _ value: String) {
        rawBytes(field, Array(value.utf8))
    }

    mutating func message(_ field: Int, _ nested: Self) {
        rawBytes(field, nested.bytes)
    }
}

/// Specification for one `NoteStoreProto` UTF-16 run in synthetic fixtures.
struct SyntheticNoteRun {
    var text: String
    var styleType: Int?
    var indent: Int = 0
    var checklistUUID: UUID?
    var checked: Bool?
    var blockQuote: Bool = false
    var fontWeight: Int = 0
    var strikethrough: Bool = false
    var underline: Bool = false
    var link: String?
    var attachment: (id: String, uti: String)?
}

/// Specification for one audio transcript word segment in synthetic fixtures.
struct SyntheticAudioWord {
    let text: String
    let start: Double
    let duration: Double
    var speaker: String?
}

/// Encodes synthetic `NoteStoreProto`, CRDT `ICTable`, and `ICTTAudioRecording` blobs.
enum NotesProtobufFixtures {
    static func gzipCompress(_ input: [UInt8]) throws -> Data {
        var stream = z_stream()
        let initRc = deflateInit2_(
            &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard initRc == Z_OK else { throw NSError(domain: "NotesFixtureGzip", code: Int(initRc)) }
        defer { deflateEnd(&stream) }

        var output = Data(count: max(128, input.count + 64))
        let status: Int32 = input.withUnsafeBytes { srcRaw in
            output.withUnsafeMutableBytes { dstRaw in
                stream.next_in = UnsafeMutablePointer<Bytef>(
                    mutating: srcRaw.bindMemory(to: Bytef.self).baseAddress
                )
                stream.avail_in = uInt(input.count)
                stream.next_out = dstRaw.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(dstRaw.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { throw NSError(domain: "NotesFixtureGzip", code: Int(status)) }
        output.count = Int(stream.total_out)
        return output
    }

    private static func encodeParagraphStyle(_ run: SyntheticNoteRun) -> NotesProtoEncoder? {
        guard run.styleType != nil || run.indent > 0 || run.checked != nil || run.blockQuote else {
            return nil
        }
        var style = NotesProtoEncoder()
        if let kind = run.styleType { style.int(1, kind) }
        if run.indent > 0 { style.int(4, run.indent) }
        if let checked = run.checked {
            var checklist = NotesProtoEncoder()
            let uuidVal = run.checklistUUID ?? UUID()
            let uuidBytes = withUnsafeBytes(of: uuidVal.uuid) { Array($0) }
            checklist.rawBytes(1, uuidBytes)
            checklist.int(2, checked ? 1 : 0)
            style.message(5, checklist)
        }
        if run.blockQuote { style.int(8, 1) }
        return style
    }

    static func encodeNoteMessage(_ runs: [SyntheticNoteRun]) -> NotesProtoEncoder {
        var note = NotesProtoEncoder()
        note.string(2, runs.map(\.text).joined())
        for run in runs {
            var attr = NotesProtoEncoder()
            attr.int(1, run.text.utf16.count)
            if let style = encodeParagraphStyle(run) {
                attr.message(2, style)
            }
            if run.fontWeight != 0 { attr.int(5, run.fontWeight) }
            if run.underline { attr.int(6, 1) }
            if run.strikethrough { attr.int(7, 1) }
            if let link = run.link { attr.string(9, link) }
            if let attachment = run.attachment {
                var info = NotesProtoEncoder()
                info.string(1, attachment.id)
                info.string(2, attachment.uti)
                attr.message(12, info)
            }
            note.message(5, attr)
        }
        return note
    }

    static func encodeNoteZData(_ runs: [SyntheticNoteRun]) throws -> Data {
        var doc = NotesProtoEncoder()
        doc.int(2, 0)
        doc.message(3, encodeNoteMessage(runs))
        var root = NotesProtoEncoder()
        root.message(2, doc)
        return try gzipCompress(root.bytes)
    }

    static func encodeTableMergeableData(
        cells: [[String]],
        deletedRows: Set<Int> = [],
        duplicateFirstColumn: Bool = false,
        rightToLeft: Bool = false
    ) throws -> Data {
        var builder = CRDTTableBuilder(
            cells: cells,
            deletedRows: deletedRows,
            duplicateFirstColumn: duplicateFirstColumn,
            rightToLeft: rightToLeft
        )
        return try gzipCompress(builder.build())
    }

    static func encodeAudioTranscriptMergeableData(
        words: [SyntheticAudioWord],
        summary: String? = nil
    ) -> Data {
        var builder = CRDTAudioTranscriptBuilder(words: words, summary: summary)
        return Data(builder.build())
    }
}

private struct CRDTTableBuilder {
    let cells: [[String]]
    let deletedRows: Set<Int>
    let duplicateFirstColumn: Bool
    let rightToLeft: Bool
    private let keys = [
        "identity", "crTableColumnDirection", "self", "crRows", "UUIDIndex", "crColumns", "cellColumns"
    ]
    private let types = ["com.apple.CRDT.NSUUID", "com.apple.notes.ICTable", "com.apple.CRDT.NSString"]
    private var uuids: [[UInt8]] = []
    private var entries: [NotesProtoEncoder] = []

    init(cells: [[String]], deletedRows: Set<Int>, duplicateFirstColumn: Bool, rightToLeft: Bool) {
        self.cells = cells
        self.deletedRows = deletedRows
        self.duplicateFirstColumn = duplicateFirstColumn
        self.rightToLeft = rightToLeft
    }

    private mutating func addUUID() -> Int {
        uuids.append(withUnsafeBytes(of: UUID().uuid) { Array($0) })
        return uuids.count - 1
    }

    private mutating func addEntry(_ entry: NotesProtoEncoder) -> Int {
        entries.append(entry)
        return entries.count - 1
    }

    private func objectID(_ idx: Int) -> NotesProtoEncoder {
        var obj = NotesProtoEncoder()
        obj.int(6, idx)
        return obj
    }

    private mutating func uuidObject(_ slot: Int) -> Int {
        var val = NotesProtoEncoder()
        val.int(2, slot)
        var item = NotesProtoEncoder()
        item.int(1, 4) // "UUIDIndex"
        item.message(2, val)
        var map = NotesProtoEncoder()
        map.int(1, 0)
        map.message(3, item)
        var obj = NotesProtoEncoder()
        obj.message(13, map)
        return addEntry(obj)
    }

    private mutating func orderedSet(count: Int, deleted: Set<Int>, duplicateFirst: Bool) -> (Int, [Int]) {
        let orderingSlots = (0..<count).map { _ in addUUID() }
        let elementSlots = (0..<count).map { _ in addUUID() }
        var array = NotesProtoEncoder()
        var emptyNote = NotesProtoEncoder()
        emptyNote.string(2, "")
        array.message(1, emptyNote)
        var order = Array(0..<count)
        if duplicateFirst, let first = order.first { order.append(first) }
        for (pos, idx) in order.enumerated() {
            var att = NotesProtoEncoder()
            att.int(1, pos)
            att.rawBytes(2, uuids[orderingSlots[idx]])
            array.message(2, att)
        }
        var contents = NotesProtoEncoder()
        for idx in 0..<count {
            var elem = NotesProtoEncoder()
            elem.message(1, objectID(uuidObject(orderingSlots[idx])))
            elem.message(2, objectID(uuidObject(elementSlots[idx])))
            contents.message(1, elem)
        }
        var active = NotesProtoEncoder()
        for idx in 0..<count where !deleted.contains(idx) {
            var elem = NotesProtoEncoder()
            let uObj = uuidObject(orderingSlots[idx])
            elem.message(1, objectID(uObj))
            elem.message(2, objectID(uObj))
            active.message(1, elem)
        }
        var ordering = NotesProtoEncoder()
        ordering.message(1, array)
        ordering.message(2, contents)
        var setMsg = NotesProtoEncoder()
        setMsg.message(1, ordering)
        setMsg.message(2, active)
        var obj = NotesProtoEncoder()
        obj.message(16, setMsg)
        return (addEntry(obj), elementSlots)
    }

    private mutating func buildCellsEntry(rowSlots: [Int], colSlots: [Int]) -> Int {
        var colsDict = NotesProtoEncoder()
        for col in 0..<colSlots.count {
            var rowsDict = NotesProtoEncoder()
            for row in 0..<rowSlots.count where !cells[row][col].isEmpty {
                var cell = NotesProtoEncoder()
                cell.message(10, NotesProtobufFixtures.encodeNoteMessage([SyntheticNoteRun(text: cells[row][col])]))
                let cellIdx = addEntry(cell)
                var elem = NotesProtoEncoder()
                elem.message(1, objectID(uuidObject(rowSlots[row])))
                elem.message(2, objectID(cellIdx))
                rowsDict.message(1, elem)
            }
            var rowContainer = NotesProtoEncoder()
            rowContainer.message(6, rowsDict)
            let rowContainerIdx = addEntry(rowContainer)
            var colElem = NotesProtoEncoder()
            colElem.message(1, objectID(uuidObject(colSlots[col])))
            colElem.message(2, objectID(rowContainerIdx))
            colsDict.message(1, colElem)
        }
        var cellCols = NotesProtoEncoder()
        cellCols.message(6, colsDict)
        return addEntry(cellCols)
    }

    mutating func build() -> [UInt8] {
        let rowCount = cells.count
        let colCount = cells.first?.count ?? 0
        let (rowsObj, rowSlots) = orderedSet(count: rowCount, deleted: deletedRows, duplicateFirst: false)
        let (colsObj, colSlots) = orderedSet(count: colCount, deleted: [], duplicateFirst: duplicateFirstColumn)
        let cellColsIdx = buildCellsEntry(rowSlots: rowSlots, colSlots: colSlots)

        var dirVal = NotesProtoEncoder()
        dirVal.string(4, rightToLeft ? "CRTableColumnDirectionRightToLeft" : "CRTableColumnDirectionLeftToRight")
        var dirItem = NotesProtoEncoder()
        dirItem.int(1, 2) // "self"
        dirItem.message(2, dirVal)
        var dirMap = NotesProtoEncoder()
        dirMap.int(1, 2)
        dirMap.message(3, dirItem)
        var dirObj = NotesProtoEncoder()
        dirObj.message(13, dirMap)
        let dirIdx = addEntry(dirObj)

        var tableMap = NotesProtoEncoder()
        tableMap.int(1, 1) // "com.apple.notes.ICTable"
        for (keyIdx, targetIdx) in [(1, dirIdx), (3, rowsObj), (5, colsObj), (6, cellColsIdx)] {
            var item = NotesProtoEncoder()
            item.int(1, keyIdx)
            item.message(2, objectID(targetIdx))
            tableMap.message(3, item)
        }
        var tableObj = NotesProtoEncoder()
        tableObj.message(13, tableMap)
        _ = addEntry(tableObj)

        var objData = NotesProtoEncoder()
        for entry in entries { objData.message(3, entry) }
        for keyName in keys { objData.string(4, keyName) }
        for typeName in types { objData.string(5, typeName) }
        for uuid in uuids { objData.rawBytes(6, uuid) }
        var wrapper = NotesProtoEncoder()
        wrapper.int(2, 0)
        wrapper.message(3, objData)
        var root = NotesProtoEncoder()
        root.message(2, wrapper)
        return root.bytes
    }
}

extension NotesProtobufFixtures {
    static func oversizedTableMergeableData() throws -> Data {
        try encodeTableMergeableData(cells: Array(repeating: Array(repeating: "", count: 100), count: 101))
    }
}
