// CRDT table decoding adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: shared mergeable-data object graph, nested-table depth and cycle limits,
// a logical cell cap, and gzip-or-raw input with a decompressed-byte ceiling.

import Foundation

/// Decoded CRDT `ICTable` grid and column direction.
public struct NotesDecodedTable: Sendable, Equatable {
    public let rows: [[String]]
    public let isRightToLeft: Bool

    public init(rows: [[String]], isRightToLeft: Bool) {
        self.rows = rows
        self.isRightToLeft = isRightToLeft
    }
}

/// The state of a CRDT in `ZMERGEABLEDATA1`: object entries [3] that refer to one another by index
/// (`ObjectID.object_index` [6]), with key names [4], type names [5], and UUIDs [6] in side lists.
/// Tables wrap the lists at [2, 3]; audio recordings store them at the root.
struct NotesMergeableGraph {
    struct CustomMap {
        let type: String
        let values: [String: NotesProtoMessage]
    }

    let objects: [NotesProtoMessage]
    let keys: [String]
    let types: [String]
    let uuids: [Data]

    init(data: Data) throws {
        let root = try NotesProtoMessage(data)
        let wrapped = root.message(2)?.message(3)
        let container = wrapped.flatMap { $0.contains(3) ? $0 : nil } ?? root
        objects = try container.allBytes(3).map(NotesProtoMessage.init)
        guard !objects.isEmpty else { throw NotesDecodingError.unrecognized }
        keys = container.strings(4)
        types = container.strings(5)
        uuids = container.allBytes(6)
    }

    func name(_ index: Int?, in names: [String]) -> String? {
        guard let index, names.indices.contains(index) else { return nil }
        return names[index]
    }

    /// The object an `ObjectID` points at directly.
    func entry(_ reference: NotesProtoMessage?) -> NotesProtoMessage? {
        guard let index = reference?.integer(6), objects.indices.contains(index) else { return nil }
        return objects[index]
    }

    /// The object an `ObjectID` refers to, following registers (`register_latest` [1]) to one with `field`.
    func object(_ reference: NotesProtoMessage?, with field: Int) -> NotesProtoMessage? {
        var reference = reference
        for _ in 0..<8 {
            guard let object = entry(reference) else { return nil }
            if object.contains(field) { return object }
            reference = object.message(1)?.message(2)
        }
        return nil
    }

    /// A `custom_map` [13] object: its type name and its values by key name.
    func customMap(_ object: NotesProtoMessage?) -> CustomMap? {
        guard let map = object?.message(13) else { return nil }
        var values: [String: NotesProtoMessage] = [:]
        for item in map.messages(3) {
            guard let key = name(item.integer(1), in: keys), let value = item.message(2) else { continue }
            values[key] = value
        }
        return CustomMap(type: name(map.integer(1), in: types) ?? "", values: values)
    }

    /// The index in `uuids` that an `ObjectID` refers to through a `com.apple.CRDT.NSUUID` object.
    func uuidIndex(_ reference: NotesProtoMessage?) -> Int? {
        let entries = object(reference, with: 13)?.message(13)?.messages(3) ?? []
        let entry = entries.first { name($0.integer(1), in: keys) == "UUIDIndex" } ?? entries.first
        guard let index = entry?.message(2)?.integer(2), uuids.indices.contains(index) else { return nil }
        return index
    }
}

/// CRDT `ICTable` mergeable-data decoder (`maximumDepth = 4`, `10_000` cells, cycle protection,
/// deleted-row filtering).
public enum NotesTableDecoder {
    public static let defaultMaxDepth = 4
    public static let maxCells = 10_000

    public static func decode(
        gzippedData: Data,
        nestedTablesByAttachmentId: [String: Data] = [:],
        maxDepth: Int = defaultMaxDepth
    ) throws -> NotesDecodedTable {
        var nested: [String: Data] = [:]
        for (identifier, data) in nestedTablesByAttachmentId {
            nested[identifier.uppercased()] = data
        }
        let walk = NestedWalk(tables: nested, maxDepth: maxDepth)
        return try decode(gzippedData, walk: walk, depth: 1, ancestors: [])
    }

    private struct NestedWalk {
        let tables: [String: Data]
        let maxDepth: Int
    }

    private static func decode(
        _ data: Data, walk: NestedWalk, depth: Int, ancestors: Set<String>
    ) throws -> NotesDecodedTable {
        let graph = try NotesMergeableGraph(data: NotesGzip.inflateIfNeeded(data))
        let table = graph.objects.first {
            graph.name($0.message(13)?.integer(1), in: graph.types) == "com.apple.notes.ICTable"
        }?.message(13)
        guard let table else { throw NotesDecodingError.unrecognized }

        let layout = layout(of: table, in: graph)
        let rowPositions = layout.rowPositions
        let columnPositions = layout.columnPositions
        // Every table has a row and a column, so an empty grid means the format is not the one read here.
        guard !rowPositions.isEmpty, !columnPositions.isEmpty else { throw NotesDecodingError.unrecognized }
        guard rowPositions.count <= maxCells / columnPositions.count else { throw NotesDecodingError.unrecognized }

        var rows = [[String]](
            repeating: [String](repeating: "", count: columnPositions.count), count: rowPositions.count
        )
        for column in layout.cellColumns?.messages(1) ?? [] {
            guard let columnPosition = graph.uuidIndex(column.message(1)).flatMap({ columnPositions[$0] }) else {
                continue
            }
            for cell in cells(of: column, in: graph) {
                guard let rowPosition = rowPositions[cell.rowIndex] else { continue }
                rows[rowPosition][columnPosition] = try cellText(
                    cell.note, walk: walk, depth: depth, ancestors: ancestors
                )
            }
        }
        // The direction is stored as a string value somewhere among the table's objects.
        let isRightToLeft = graph.objects.contains { object in
            (object.message(13)?.messages(3) ?? []).contains {
                $0.message(2)?.string(4) == "CRTableColumnDirectionRightToLeft"
            }
        }
        return NotesDecodedTable(rows: isRightToLeft ? rows.map { $0.reversed() } : rows, isRightToLeft: isRightToLeft)
    }

    private struct Layout {
        var rowPositions: [Int: Int] = [:]
        var columnPositions: [Int: Int] = [:]
        var cellColumns: NotesProtoMessage?
    }

    private static func layout(of table: NotesProtoMessage, in graph: NotesMergeableGraph) -> Layout {
        var layout = Layout()
        for entry in table.messages(3) {
            switch graph.name(entry.integer(1), in: graph.keys) {
            case "crRows": layout.rowPositions = positions(of: entry.message(2), in: graph)
            case "crColumns": layout.columnPositions = positions(of: entry.message(2), in: graph)
            case "cellColumns": layout.cellColumns = graph.object(entry.message(2), with: 6)?.message(6)
            default: break
            }
        }
        return layout
    }

    private struct Cell {
        let rowIndex: Int
        let note: NotesProtoMessage
    }

    /// One column's cells: the index of each row's UUID and the cell's `Note`.
    private static func cells(of column: NotesProtoMessage, in graph: NotesMergeableGraph) -> [Cell] {
        let entries = graph.object(column.message(2), with: 6)?.message(6)?.messages(1) ?? []
        return entries.compactMap { entry in
            guard let rowIndex = graph.uuidIndex(entry.message(1)),
                  let note = graph.object(entry.message(2), with: 10)?.message(10) else { return nil }
            return Cell(rowIndex: rowIndex, note: note)
        }
    }

    /// The positions of the rows or columns an ordered set lists, keyed by the index of the UUID cells use.
    ///
    /// The set's ordering lists UUIDs by position (`array` [1, 1], `attachment` [2]) and maps each to the UUID
    /// of its row or column (`contents` [1, 2]). The set's `elements` [2] hold the positions that have not been
    /// deleted. A row or column listed twice, as conflicting moves can leave it, takes its first position.
    private static func positions(of reference: NotesProtoMessage?, in graph: NotesMergeableGraph) -> [Int: Int] {
        guard let orderedSet = graph.object(reference, with: 16)?.message(16),
              let ordering = orderedSet.message(1) else { return [:] }
        var contents: [Int: Int] = [:]
        for element in ordering.message(2)?.messages(1) ?? [] {
            if let key = graph.uuidIndex(element.message(1)), let value = graph.uuidIndex(element.message(2)) {
                contents[key] = value
            }
        }
        let elements = Set(
            (orderedSet.message(2)?.messages(1) ?? []).compactMap { graph.uuidIndex($0.message(1)) }
        )
        var positions: [Int: Int] = [:]
        for attachment in ordering.message(1)?.messages(2) ?? [] {
            guard let uuid = attachment.bytes(2), let index = graph.uuids.firstIndex(of: uuid) else { continue }
            if !elements.isEmpty, !elements.contains(index) { continue }
            let value = contents[index] ?? index
            if positions[value] == nil {
                positions[value] = positions.count
            }
        }
        return positions
    }

    /// A cell's text. A nested table attachment is flattened in place while depth and ancestry allow it.
    private static func cellText(
        _ note: NotesProtoMessage, walk: NestedWalk, depth: Int, ancestors: Set<String>
    ) throws -> String {
        var text = ""
        for segment in NotesDocument(note: note).segments {
            guard let identifier = segment.run.attachmentID else {
                text += segment.text
                continue
            }
            text += segment.text.replacingOccurrences(of: "\u{FFFC}", with: "")
            guard depth < walk.maxDepth, !ancestors.contains(identifier), let data = walk.tables[identifier] else {
                continue
            }
            let nested = try decode(data, walk: walk, depth: depth + 1, ancestors: ancestors.union([identifier]))
            text += nested.rows.map { $0.joined(separator: ", ") }.joined(separator: "; ")
        }
        return text.replacingOccurrences(of: "\u{2028}", with: "\n").trimmingCharacters(in: .newlines)
    }
}
