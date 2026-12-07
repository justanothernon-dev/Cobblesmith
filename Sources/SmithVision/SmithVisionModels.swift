import Foundation

/// Structured cell recognized inside a scanned document table by `SmithVision`.
public struct SmithRecognizedTableCell: Codable, Sendable, Equatable {
    public let rowRange: ClosedRange<Int>
    public let columnRange: ClosedRange<Int>
    public let text: String

    public init(rowRange: ClosedRange<Int>, columnRange: ClosedRange<Int>, text: String) {
        self.rowRange = rowRange
        self.columnRange = columnRange
        self.text = text
    }
}

/// Structured table recognized inside a scanned document by `SmithVision`.
public struct SmithRecognizedTable: Codable, Sendable, Equatable {
    public let rows: [[SmithRecognizedTableCell]]
    public let rowCount: Int
    public let columnCount: Int

    public init(rows: [[SmithRecognizedTableCell]], rowCount: Int, columnCount: Int) {
        self.rows = rows
        self.rowCount = rowCount
        self.columnCount = columnCount
    }
}

/// Bulleted or numbered list recognized inside a scanned document by `SmithVision`.
public struct SmithRecognizedList: Codable, Sendable, Equatable {
    public let items: [String]

    public init(items: [String]) {
        self.items = items
    }
}

/// Barcode or QR payload recognized inside a scanned document by `SmithVision`.
public struct SmithRecognizedBarcode: Codable, Sendable, Equatable {
    public let symbology: String
    public let payload: String

    public init(symbology: String, payload: String) {
        self.symbology = symbology
        self.payload = payload
    }
}

/// Complete structured extraction output returned by `DocumentVisionExtractor`.
public struct SmithRecognizedDocument: Codable, Sendable, Equatable {
    public let text: String
    public let paragraphs: [String]
    public let tables: [SmithRecognizedTable]
    public let lists: [SmithRecognizedList]
    public let barcodes: [SmithRecognizedBarcode]

    public init(
        text: String,
        paragraphs: [String] = [],
        tables: [SmithRecognizedTable] = [],
        lists: [SmithRecognizedList] = [],
        barcodes: [SmithRecognizedBarcode] = []
    ) {
        self.text = text
        self.paragraphs = paragraphs
        self.tables = tables
        self.lists = lists
        self.barcodes = barcodes
    }
}
