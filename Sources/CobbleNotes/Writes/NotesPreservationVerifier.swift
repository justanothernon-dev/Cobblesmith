import Foundation
import SmithCore

enum NotesPreservationVerifier {
    static func check(_ note: NotesNoteRow, in reader: NotesSQLiteReader) throws {
        if note.hasLegacyHTML, note.dataOpt == nil {
            throw NotesErrors.blocked("unsupported_legacy_note", "This Note uses legacy HTML storage.")
        }
        let rich = NotesErrors.blocked("rich_content_protected", "A basic update would replace native Note content.")
        if note.hasChecklist || note.attachmentCount > 0 { throw rich }
        let schema = reader.schema
        let attachments = try reader.snapshot.query("""
            SELECT 1 FROM \(NotesSchema.objectTable) a WHERE \(schema.live("a")) AND (
                (a.Z_ENT = \(schema.entity("ICInlineAttachment")) AND \(schema.sql(.inlineNote, "a")) = ?)
                OR (a.Z_ENT = \(schema.entity("ICAttachment")) AND \(schema.sql(.attachmentNote, "a")) = ?))
            LIMIT 1
            """, [.integer(note.primaryKey), .integer(note.primaryKey)])
        guard attachments.isEmpty else { throw rich }
        guard let data = try reader.noteData(for: note.primaryKey) else {
            if note.hasLegacyHTML {
                throw NotesErrors.blocked("unsupported_legacy_note", "This Note uses legacy HTML storage.")
            }
            return // An empty Note has no stored body to preserve.
        }
        guard let document = try? NotesDocument(gzippedData: data) else { throw NotesErrors.noteUnreadable }
        if document.text.contains("\u{FFFC}") || document.runs.contains(where: { run in
            run.paragraphStyle?.isChecklist == true || run.paragraphStyle?.styleType == 103 ||
                run.attachmentID != nil || run.link != nil
        }) { throw rich }
    }
}
