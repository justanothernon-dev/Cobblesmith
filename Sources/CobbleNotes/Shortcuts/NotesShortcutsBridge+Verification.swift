import Foundation
import SmithCore

/// Which preconditions a snapshot of the target **Note** enforces.
enum NotesRichGuard {
    /// A change: refuses Locked, shared, and trashed Notes and a stale `--if-revision`.
    case write(revision: String?)
    /// A PDF export reads the Note, so only a Locked Note is refused.
    case export
    /// Post-write readback of a Note that already passed its guard.
    case readback
}

/// The decoded rich content of one **Note** at one moment, compared before and after a helper Shortcut run.
struct NotesRichState: Sendable {
    let item: NoteReadItem
    var receipt: NotesWriteReceipt
    let bodyVersion: Int64?
    let pinned: Bool

    /// Inline hashtag and link tokens come and go with tag and text edits, so they are not preserved objects.
    var attachmentIDs: Set<String> {
        Set((item.attachments ?? []).filter { !$0.typeUti.hasPrefix("com.apple.notes.inlinetextattachment") }
            .map { $0.id.uppercased() })
    }

    var checklistIDs: Set<String> { Set((item.checklists ?? []).map { $0.id.uppercased() }) }
    var tableIDs: Set<String> { Set((item.tables ?? []).map { $0.attachmentId.uppercased() }) }
    var tags: Set<String> { Set((item.tags ?? []).map(NotesMarkdownRenderer.normalizedTag)) }

    /// One line of body text the helper Shortcut uses, with the exact title, to single out this Note.
    var scopeText: String {
        let lines = (item.plainText ?? "").components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != item.title && !$0.contains("\u{FFFC}") }
        guard let longest = lines.max(by: { $0.count < $1.count }) else { return item.title }
        return String(longest.prefix(120))
    }

    func bodyChanged(since before: NotesRichState) -> Bool {
        bodyVersion != before.bodyVersion || item.plainText != before.item.plainText
    }

    /// Every attachment, Checklist Item, and table that existed before is still there.
    func preserves(_ before: NotesRichState) -> Bool {
        before.attachmentIDs.isSubset(of: attachmentIDs) && before.checklistIDs.isSubset(of: checklistIDs)
            && before.tableIDs.isSubset(of: tableIDs)
    }
}

extension NotesSQLiteReader {
    func richState(_ id: String, action: String, guarding guardrail: NotesRichGuard) throws -> NotesRichState {
        let row: NotesNoteRow
        switch guardrail {
        case let .write(revision):
            row = try checkedNote(id, revision: revision)
            if row.hasLegacyHTML, row.dataOpt == nil {
                throw NotesErrors.blocked("unsupported_legacy_note", "This Note uses legacy HTML storage.")
            }
        case .export:
            row = try note(matching: id)
            guard !row.isLocked else { throw NotesErrors.noteLocked }
        case .readback:
            row = try note(matching: id, includeDeleted: true)
            guard !row.isLocked else { throw NotesErrors.noteLocked }
        }
        var item = item(for: row, view: .full)
        let failClosed: Bool
        switch guardrail {
        case .export: failClosed = false
        case .write, .readback: failClosed = true
        }
        // Native content that cannot be decoded cannot be proven preserved, so writes refuse it.
        try hydrate(&item, from: row, wrapUntrusted: false, failClosed: failClosed)
        var receipt = noteReceipt(row, action: action)
        receipt.engine = "shortcuts"
        return NotesRichState(item: item, receipt: receipt, bodyVersion: row.dataOpt, pinned: row.isPinned)
    }
}

/// Request text the bridge builds for the helper Shortcut.
enum NotesRichContent {
    /// Text Notes' Markdown import shows literally: no emphasis, link, table, heading, or autolink, on one line.
    static func escapeMarkdownLiteral(_ text: String) -> String {
        var escaped = text.replacingOccurrences(of: "&", with: "&amp;")
        for mark in ["\\", "|", "*", "_", "~", "`", "[", "]", "#", "<", ">"] {
            escaped = escaped.replacingOccurrences(of: mark, with: "\\" + mark)
        }
        return escaped.replacingOccurrences(of: ":", with: "&#58;").replacingOccurrences(of: "\r\n", with: "&#10;")
            .replacingOccurrences(of: "\r", with: "&#10;").replacingOccurrences(of: "\n", with: "&#10;")
    }

    /// A Markdown table whose first row is the header, below an optional escaped caption.
    static func tableMarkdown(rows: [[String]], name: String?) -> String {
        let caption = name.flatMap { $0.isEmpty ? nil : escapeMarkdownLiteral($0) + "\n\n" } ?? ""
        let lines = rows.map { "| " + $0.map(escapeMarkdownLiteral).joined(separator: " | ") + " |" }
        let divider = "|" + String(repeating: " --- |", count: rows.first?.count ?? 0)
        return caption + ([lines.first ?? "", divider] + lines.dropFirst()).joined(separator: "\n")
    }

    /// A native Note Link to another Note, labelled with escaped literal text.
    static func linkMarkdown(targetIdentifier: String, label: String) -> String {
        "[\(escapeMarkdownLiteral(label))](applenotes:note/\(targetIdentifier))"
    }

    /// A Markdown line with its heading marks removed, as Notes shows it in a title.
    static func headingText(_ line: String) -> String {
        var text = Substring(line.trimmingCharacters(in: .whitespaces))
        while text.hasPrefix("#") { text.removeFirst() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// The Markdown handed to Notes: the title becomes the first heading unless the body already opens with it.
    static func markdownDocument(title: String?, body: String?) -> String {
        let body = body ?? ""
        guard let title, !title.isEmpty else { return body }
        let opening = body.components(separatedBy: .newlines).first.map(headingText)
        if opening == title { return body }
        return body.isEmpty ? "# \(title)" : "# \(title)\n\n\(body)"
    }

    /// Rows of a comma-separated table with quoted fields; every row must have the same number of cells, and
    /// the table may hold at most `NotesTableDecoder.maxCells` cells.
    static func parseCSV(_ csv: String) throws -> [[String]] {
        let invalid = NotesErrors.usage("invalid_csv", "Supply CSV rows that all have the same number of cells.")
        guard var rows = splitCSV(csv) else { throw invalid }
        rows.removeAll { $0 == [""] }
        guard let width = rows.first?.count, rows.allSatisfy({ $0.count == width }) else { throw invalid }
        guard rows.count * width <= NotesTableDecoder.maxCells else {
            throw NotesErrors.usage("invalid_csv", "Supply a table of at most \(NotesTableDecoder.maxCells) cells.")
        }
        return rows
    }

    /// `nil` when a quoted field never closes.
    private static func splitCSV(_ csv: String) -> [[String]]? {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var justClosed = false
        let text = csv.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for character in text {
            let reopened = justClosed && character == "\""
            justClosed = false
            switch (quoted, character) {
            case (true, "\""): (quoted, justClosed) = (false, true)
            case (true, _): field.append(character)
            case (false, "\"") where reopened: (quoted, field) = (true, field + "\"")
            case (false, "\"") where field.isEmpty: quoted = true
            case (false, ","): (row, field) = (row + [field], "")
            case (false, "\n"): (rows, row, field) = (rows + [row + [field]], [], "")
            default: field.append(character)
            }
        }
        guard !quoted else { return nil }
        if !field.isEmpty || !row.isEmpty { rows.append(row + [field]) }
        return rows
    }
}
