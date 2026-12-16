import Foundation
import SmithCore

/// Which preconditions a snapshot of the target **Note** enforces.
enum NotesRichGuard {
    /// A change: refuses Locked, shared, and trashed Notes.
    case write
    /// A PDF export reads the Note, so only a Locked Note is refused.
    case export
    /// Post-write readback of a Note that already passed its guard.
    case readback
}

/// The decoded rich content of one **Note** at one moment, compared before and after a helper Shortcut run.
struct NotesRichState: Sendable {
    let item: NoteReadItem
    /// The decoded body as plain text.
    let plainText: String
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
        let lines = plainText.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != item.title && !$0.contains("\u{FFFC}") }
        guard let longest = lines.max(by: { $0.count < $1.count }) else { return item.title }
        return String(longest.prefix(120))
    }

    func bodyChanged(since before: NotesRichState) -> Bool {
        bodyVersion != before.bodyVersion || plainText != before.plainText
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
        case .write:
            row = try checkedNote(id, revision: nil)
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
        var item = item(for: row)
        let failClosed: Bool
        switch guardrail {
        case .export: failClosed = false
        case .write, .readback: failClosed = true
        }
        // Native content that cannot be decoded cannot be proven preserved, so writes refuse it.
        let body = try hydrate(&item, from: row, wrapUntrusted: false, failClosed: failClosed)
        var receipt = noteReceipt(row, action: action)
        receipt.engine = "shortcuts"
        return NotesRichState(
            item: item, plainText: body.plainText, receipt: receipt, bodyVersion: row.dataOpt, pinned: row.isPinned
        )
    }
}

/// Request text the bridge builds for the helper Shortcut.
enum NotesRichContent {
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
}
