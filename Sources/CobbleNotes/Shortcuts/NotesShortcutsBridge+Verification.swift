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
        }
        var item = item(for: row, view: .full)
        try hydrate(&item, from: row, wrapUntrusted: false)
        var receipt = noteReceipt(row, action: action)
        receipt.engine = "shortcuts"
        return NotesRichState(item: item, receipt: receipt, bodyVersion: row.dataOpt, pinned: row.isPinned)
    }
}

/// Request text the bridge builds for the helper Shortcut.
enum NotesRichContent {
    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func tableHTML(rows: [[String]], name: String?) -> String {
        let caption = name.flatMap { $0.isEmpty ? nil : "<div>\(escapeHTML($0))</div>" } ?? "<div><br></div>"
        let body = rows.map { row in
            "<tr>" + row.map { "<td>\(escapeHTML($0))</td>" }.joined() + "</tr>"
        }.joined()
        return caption + "<table>" + body + "</table>"
    }

    static func linkHTML(targetIdentifier: String, label: String) -> String {
        "<div><a href=\"applenotes:note/\(targetIdentifier.lowercased())\">\(escapeHTML(label))</a></div>"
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

    /// Rows of a comma-separated table with quoted fields; every row must have the same number of cells.
    static func parseCSV(_ csv: String) throws -> [[String]] {
        let invalid = NotesErrors.usage("invalid_csv", "Supply CSV rows that all have the same number of cells.")
        guard var rows = splitCSV(csv) else { throw invalid }
        rows.removeAll { $0 == [""] }
        guard let width = rows.first?.count, rows.allSatisfy({ $0.count == width }) else { throw invalid }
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
