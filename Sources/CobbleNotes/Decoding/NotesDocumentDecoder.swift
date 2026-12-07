// NoteStoreProto attribute-run decoding adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: checklist UUID capture, run slices shared by table cells, and bounded gzip input.

import Foundation

/// The text of a **Note** and the attributes of its UTF-16 runs, as stored in `ZICNOTEDATA.ZDATA`.
///
/// Field numbers: `NoteStoreProto.document` [2], `Document.note` [3], `Note.note_text` [2] and repeated
/// `attribute_run` [5]; `AttributeRun.length` [1], `paragraph_style` [2], `font_weight` [5],
/// `strikethrough` [7], `link` [9], `attachment_info` [12]; `ParagraphStyle.style_type` [1],
/// `indent_amount` [4], `checklist` [5] (`uuid` [1], `done` [2]), `block_quote` [8].
struct NotesDocument: Sendable {
    struct ParagraphStyle: Sendable, Equatable {
        /// `0` title, `1` heading, `2` subheading, `4` monospaced, `100...102` lists, `103` checklist; `nil` body.
        var styleType: Int?
        var indent = 0
        var isChecklist = false
        var checklistID: String?
        var isChecked = false
        var isBlockQuote = false

        init(_ message: NotesProtoMessage) {
            styleType = message.integer(1)
            indent = max(0, message.integer(4) ?? 0)
            if let checklist = message.message(5) {
                isChecklist = true
                checklistID = checklist.bytes(1).flatMap(NotesDocument.uuidString)
                isChecked = checklist.integer(2) == 1
            }
            isBlockQuote = (message.integer(8) ?? 0) != 0
        }
    }

    struct Run: Sendable {
        /// The number of UTF-16 code units the run covers.
        var length: Int
        var paragraphStyle: ParagraphStyle?
        var isBold = false
        var isItalic = false
        var isStrikethrough = false
        var link: String?
        var attachmentID: String?
        var attachmentUTI: String?

        init(length: Int) {
            self.length = length
        }

        init(_ message: NotesProtoMessage) {
            length = max(0, message.integer(1) ?? 0)
            paragraphStyle = message.message(2).map(ParagraphStyle.init)
            // 1 is bold, 2 italic, and 3 both.
            let fontWeight = message.integer(5) ?? 0
            isBold = fontWeight == 1 || fontWeight == 3
            isItalic = fontWeight == 2 || fontWeight == 3
            isStrikethrough = (message.integer(7) ?? 0) != 0
            link = message.string(9).flatMap { $0.isEmpty ? nil : $0 }
            if let info = message.message(12), let identifier = info.string(1), !identifier.isEmpty {
                attachmentID = identifier.uppercased()
                attachmentUTI = info.string(2).flatMap { $0.isEmpty ? nil : $0 }
            }
        }
    }

    /// A stretch of text covered by one run.
    struct Segment: Sendable {
        let text: String
        let run: Run
    }

    /// A paragraph and the run segments that make it up, without its line feed.
    struct Paragraph: Sendable {
        var segments: [Segment] = []
        /// The paragraph style of the run that holds the paragraph's first character.
        var style: ParagraphStyle?
    }

    let text: String
    let runs: [Run]

    /// Decodes gzipped `ZICNOTEDATA.ZDATA`.
    init(gzippedData: Data, maxDecompressedBytes: Int = NotesGzip.defaultMaxDecompressedBytes) throws {
        let root = try NotesProtoMessage(NotesGzip.gunzip(gzippedData, maxDecompressedBytes: maxDecompressedBytes))
        guard let note = root.message(2)?.message(3) else { throw NotesDecodingError.unrecognized }
        self.init(note: note)
    }

    /// Reads a `Note` message, as found in note contents, table cells, and transcript summaries.
    init(note: NotesProtoMessage) {
        text = note.string(2) ?? ""
        runs = note.messages(5).map(Run.init)
    }

    /// Attachment identifiers in body order, without repeats.
    var attachmentIDs: [String] {
        var seen: Set<String> = []
        return runs.compactMap(\.attachmentID).filter { seen.insert($0).inserted }
    }

    /// The text cut at run boundaries. Text past the last run is treated as body text.
    var segments: [Segment] {
        let text = self.text as NSString
        var runs = self.runs
        let covered = runs.reduce(0) { $0 + $1.length }
        if covered < text.length {
            runs.append(Run(length: text.length - covered))
        }
        var segments: [Segment] = []
        var offset = 0
        for run in runs where offset < text.length {
            let length = min(run.length, text.length - offset)
            guard length > 0 else { continue }
            segments.append(Segment(text: text.substring(with: NSRange(location: offset, length: length)), run: run))
            offset += length
        }
        return segments
    }

    /// The text split into paragraphs at line feeds, each with the run segments that cover it.
    var paragraphs: [Paragraph] {
        var paragraphs: [Paragraph] = []
        var current = Paragraph()
        var hasStyle = false
        for segment in segments {
            let lines = segment.text.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let endsParagraph = index < lines.count - 1
                // An empty paragraph's first character is its line feed.
                if !hasStyle, !line.isEmpty || endsParagraph {
                    current.style = segment.run.paragraphStyle
                    hasStyle = true
                }
                if !line.isEmpty {
                    current.segments.append(Segment(text: line, run: segment.run))
                }
                if endsParagraph {
                    paragraphs.append(current)
                    current = Paragraph()
                    hasStyle = false
                }
            }
        }
        if !current.segments.isEmpty {
            paragraphs.append(current)
        }
        return paragraphs
    }

    static func uuidString(_ bytes: Data) -> String? {
        guard bytes.count == 16 else { return nil }
        return bytes.withUnsafeBytes { raw in
            raw.bindMemory(to: UInt8.self).baseAddress.map { NSUUID(uuidBytes: $0).uuidString }
        }
    }
}
