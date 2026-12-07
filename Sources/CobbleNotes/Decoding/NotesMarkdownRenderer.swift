// Markdown rendering of note paragraphs adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: checklist items with protobuf UUIDs, inline hashtag and link attachments,
// GFM tables, and plain-text output beside the Markdown.

import Foundation

/// Rendered Markdown, plain text, checklists, inline hashtag tokens, and attachment markers from `NoteStoreProto`.
public struct NotesRenderedBody: Sendable, Equatable {
    public let markdown: String
    public let plainText: String
    public let checklists: [NotesChecklistItem]
    public let inlineHashtags: [String]
    public let inlineLinks: [(url: String, text: String)]
    public let attachmentIdsInBody: [String]

    public init(
        markdown: String,
        plainText: String,
        checklists: [NotesChecklistItem] = [],
        inlineHashtags: [String] = [],
        inlineLinks: [(url: String, text: String)] = [],
        attachmentIdsInBody: [String] = []
    ) {
        self.markdown = markdown
        self.plainText = plainText
        self.checklists = checklists
        self.inlineHashtags = inlineHashtags
        self.inlineLinks = inlineLinks
        self.attachmentIdsInBody = attachmentIdsInBody
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.markdown == rhs.markdown
            && lhs.plainText == rhs.plainText
            && lhs.checklists == rhs.checklists
            && lhs.inlineHashtags == rhs.inlineHashtags
            && lhs.attachmentIdsInBody == rhs.attachmentIdsInBody
            && lhs.inlineLinks.count == rhs.inlineLinks.count
            && zip(lhs.inlineLinks, rhs.inlineLinks).allSatisfy { $0.url == $1.url && $0.text == $1.text }
    }
}

/// Renders `ZICNOTEDATA.ZDATA` gzipped `NoteStoreProto` blobs into Markdown, plain text, and structured runs.
public enum NotesMarkdownRenderer {
    public static func render(
        gzippedNoteData: Data,
        tablesByAttachmentId: [String: [[String]]] = [:],
        inlineHashtagsByAttachmentId: [String: String] = [:],
        inlineLinksByAttachmentId: [String: (url: String, text: String)] = [:]
    ) throws -> NotesRenderedBody {
        let document = try NotesDocument(gzippedData: gzippedNoteData)
        var renderer = NotesBodyRenderer(
            tables: uppercasedKeys(tablesByAttachmentId),
            hashtags: uppercasedKeys(inlineHashtagsByAttachmentId),
            links: uppercasedKeys(inlineLinksByAttachmentId)
        )
        for paragraph in document.paragraphs {
            renderer.add(paragraph)
        }
        return renderer.finish(attachmentIDs: document.attachmentIDs)
    }

    /// Lowercased tag text without its leading `#`.
    static func normalizedTag(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed).lowercased()
    }

    static func tableMarkdown(_ rows: [[String]]) -> String {
        let width = rows.map(\.count).max() ?? 0
        guard width > 0 else { return "" }
        func line(_ cells: [String]) -> String {
            let padded = cells + [String](repeating: "", count: width - cells.count)
            let escaped = padded.map {
                $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
            }
            return "| " + escaped.joined(separator: " | ") + " |"
        }
        var lines = [line(rows[0]), line([String](repeating: "---", count: width))]
        lines += rows.dropFirst().map(line)
        return lines.joined(separator: "\n")
    }

    private static func uppercasedKeys<Value>(_ values: [String: Value]) -> [String: Value] {
        var result: [String: Value] = [:]
        for (key, value) in values {
            result[key.uppercased()] = value
        }
        return result
    }
}

/// One inline stretch of a paragraph. A literal piece is already Markdown and takes no emphasis markers.
private struct NotesInlinePiece {
    var text: String
    var isBold = false
    var isItalic = false
    var isStrikethrough = false
    var link: String?
    var isLiteral = false

    func hasSameStyle(as other: Self) -> Bool {
        !isLiteral && !other.isLiteral && isBold == other.isBold && isItalic == other.isItalic
            && isStrikethrough == other.isStrikethrough && link == other.link
    }

    var markdown: String {
        guard !isLiteral else { return text }
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return text }
        let leading = String(text.prefix { $0.isWhitespace })
        let trailing = String(text.reversed().prefix { $0.isWhitespace }.reversed())
        let marker = isBold && isItalic ? "***" : isBold ? "**" : isItalic ? "*" : ""
        var body = marker + core + marker
        if isStrikethrough { body = "~~" + body + "~~" }
        if let link { body = "[" + body + "](" + link + ")" }
        return leading + body + trailing
    }
}

/// What one paragraph's segments rendered to.
private struct NotesInlineOutput {
    var pieces: [NotesInlinePiece] = []
    var plain = ""
    var tables: [[[String]]] = []
    var openLink: String?

    mutating func append(_ piece: NotesInlinePiece, plain text: String) {
        plain += text
        if let last = pieces.last, last.hasSameStyle(as: piece) {
            pieces[pieces.count - 1].text += piece.text
        } else {
            pieces.append(piece)
        }
    }

    var markdown: String {
        pieces.map(\.markdown).joined()
    }
}

private struct NotesBodyRenderer {
    enum BlockKind {
        case paragraph, heading, list, quote, code, table
    }

    struct Block {
        let kind: BlockKind
        let text: String
    }

    let tables: [String: [[String]]]
    let hashtags: [String: String]
    let links: [String: (url: String, text: String)]

    private var blocks: [Block] = []
    private var plainLines: [String] = []
    private var codeLines: [String] = []
    private var checklists: [NotesChecklistItem] = []
    private var inlineHashtags: [String] = []
    private var inlineLinks: [(url: String, text: String)] = []
    private var renderedTables: Set<String> = []
    private var numberedCounters: [Int: Int] = [:]

    init(
        tables: [String: [[String]]], hashtags: [String: String], links: [String: (url: String, text: String)]
    ) {
        self.tables = tables
        self.hashtags = hashtags
        self.links = links
    }

    mutating func add(_ paragraph: NotesDocument.Paragraph) {
        var output = NotesInlineOutput()
        for segment in paragraph.segments {
            collect(segment, into: &output)
        }
        let style = paragraph.style
        plainLines.append(output.plain)
        plainLines += output.tables.map { $0.map { $0.joined(separator: "\t") }.joined(separator: "\n") }
        if style?.styleType == 4 {
            codeLines.append(output.plain)
            return
        }
        flushCode()
        let prefix = self.prefix(for: style)
        let markdown = output.markdown.replacingOccurrences(of: "\n", with: "  \n")
        if !markdown.trimmingCharacters(in: .whitespaces).isEmpty {
            blocks.append(Block(kind: prefix.kind, text: prefix.text + markdown))
        }
        if let style, style.styleType == 103 || style.isChecklist {
            checklists.append(NotesChecklistItem(
                id: style.checklistID ?? "",
                text: output.plain.trimmingCharacters(in: .whitespaces),
                checked: style.isChecked,
                indent: style.indent
            ))
        }
        blocks += output.tables.map { Block(kind: .table, text: NotesMarkdownRenderer.tableMarkdown($0)) }
    }

    mutating func finish(attachmentIDs: [String]) -> NotesRenderedBody {
        flushCode()
        var markdown = ""
        var previous: BlockKind?
        for block in blocks {
            if let previous {
                let tight = previous == block.kind && (block.kind == .list || block.kind == .quote)
                markdown += tight ? "\n" : "\n\n"
            }
            markdown += block.text
            previous = block.kind
        }
        return NotesRenderedBody(
            markdown: markdown,
            plainText: plainLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
            checklists: checklists,
            inlineHashtags: inlineHashtags,
            inlineLinks: inlineLinks,
            attachmentIdsInBody: attachmentIDs
        )
    }

    private mutating func flushCode() {
        guard !codeLines.isEmpty else { return }
        blocks.append(Block(kind: .code, text: "```\n" + codeLines.joined(separator: "\n") + "\n```"))
        codeLines = []
    }

    private mutating func prefix(for style: NotesDocument.ParagraphStyle?) -> Block {
        let indent = String(repeating: "    ", count: style?.indent ?? 0)
        let styleType = style?.styleType ?? (style?.isChecklist == true ? 103 : -1)
        if styleType != 102 { numberedCounters = [:] }
        var block: Block
        switch styleType {
        case 0: block = Block(kind: .heading, text: "# ")
        case 1: block = Block(kind: .heading, text: "## ")
        case 2: block = Block(kind: .heading, text: "### ")
        case 100, 101: block = Block(kind: .list, text: indent + "- ")
        case 102:
            let level = style?.indent ?? 0
            let number = (numberedCounters[level] ?? 0) + 1
            numberedCounters = numberedCounters.filter { $0.key < level }
            numberedCounters[level] = number
            block = Block(kind: .list, text: indent + "\(number). ")
        case 103: block = Block(kind: .list, text: indent + (style?.isChecked == true ? "- [x] " : "- [ ] "))
        default: block = Block(kind: .paragraph, text: "")
        }
        if style?.isBlockQuote == true {
            block = Block(kind: .quote, text: "> " + block.text)
        }
        return block
    }

    private mutating func collect(_ segment: NotesDocument.Segment, into output: inout NotesInlineOutput) {
        let run = segment.run
        if let identifier = run.attachmentID {
            output.openLink = nil
            // A hashtag run that spells its tag out proves the Note Tag even without its inline attachment row.
            if run.attachmentUTI == NotesSQLiteReader.hashtagUTI, hashtags[identifier] == nil {
                let spelled = NotesMarkdownRenderer.normalizedTag(
                    segment.text.replacingOccurrences(of: "\u{FFFC}", with: "")
                )
                if !spelled.isEmpty, !inlineHashtags.contains(spelled) { inlineHashtags.append(spelled) }
            }
            for character in segment.text {
                if character == "\u{FFFC}" {
                    appendAttachment(identifier, into: &output)
                } else {
                    output.append(NotesInlinePiece(text: String(character), isLiteral: true), plain: String(character))
                }
            }
            return
        }
        let text = segment.text
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
        guard !text.isEmpty else { return }
        if let link = run.link {
            if output.openLink == link, !inlineLinks.isEmpty {
                inlineLinks[inlineLinks.count - 1].text += text
            } else {
                inlineLinks.append((url: link, text: text))
            }
        }
        output.openLink = run.link
        output.append(
            NotesInlinePiece(
                text: text, isBold: run.isBold, isItalic: run.isItalic,
                isStrikethrough: run.isStrikethrough, link: run.link
            ),
            plain: text
        )
    }

    private mutating func appendAttachment(_ identifier: String, into output: inout NotesInlineOutput) {
        if let tag = hashtags[identifier] {
            let normalized = NotesMarkdownRenderer.normalizedTag(tag)
            guard !normalized.isEmpty else { return }
            if !inlineHashtags.contains(normalized) { inlineHashtags.append(normalized) }
            let display = tag.hasPrefix("#") ? tag : "#" + tag
            output.append(NotesInlinePiece(text: display, isLiteral: true), plain: display)
        } else if let link = links[identifier] {
            let text = link.text.isEmpty ? link.url : link.text
            inlineLinks.append((url: link.url, text: text))
            output.append(NotesInlinePiece(text: "[" + text + "](" + link.url + ")", isLiteral: true), plain: text)
        } else if let rows = tables[identifier], renderedTables.insert(identifier).inserted {
            output.tables.append(rows)
        }
    }
}
