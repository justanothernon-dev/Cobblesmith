import Foundation
import SmithSQLite

struct MailPredicate {
    private var clauses = ["(m.flags & 2) = 0"]
    private(set) var bindings: [SmithSQLiteValue] = []
    var sql: String { clauses.joined(separator: " AND ") }

    init(_ filters: [MailSearchQuery.Filter], contacts: MailContacts, drafts: Bool) throws {
        if drafts { clauses.append(Self.mailboxMatch(Self.role("drafts"))) }
        for filter in filters {
            switch filter {
            case let .from(value), let .recipient(value):
                let handles = try contacts.searchHandles(value)
                let match = "COLLATE NOCASE IN (SELECT value FROM json_each(CAST(? AS TEXT)))"
                if case .from = filter { clauses.append("a.address " + match) } else {
                    clauses.append("""
                    EXISTS (SELECT 1 FROM recipients r JOIN addresses t ON t.rowid = r.address
                            WHERE r.message = m.rowid AND r.type = 0 AND t.address \(match))
                    """)
                }
                bindings.append(.blob(try JSONEncoder().encode(handles)))
            default: appendMetadata(filter)
            }
        }
    }

    mutating func constrain(_ clause: String, _ values: SmithSQLiteValue...) {
        clauses.append(clause)
        bindings.append(contentsOf: values)
    }

    private mutating func appendMetadata(_ filter: MailSearchQuery.Filter) {
        switch filter {
        case let .read(read): clauses.append(read ? "(m.flags & 1) != 0" : "(m.flags & 1) = 0")
        case .flagged: clauses.append("(m.flags & 16) != 0")
        case .attachment: clauses.append("EXISTS (SELECT 1 FROM attachments WHERE message = m.rowid)")
        case let .subject(text):
            clauses.append("instr(lower(coalesce(m.subject_prefix, '') || s.subject), lower(?)) > 0")
            bindings.append(.text(text))
        case let .after(seconds):
            clauses.append("m.date_received >= ?")
            bindings.append(.integer(seconds))
        case let .before(seconds):
            clauses.append("m.date_received < ?")
            bindings.append(.integer(seconds))
        case let .mailbox(path):
            clauses.append(Self.mailboxMatch(MailQueries.pathCondition))
            bindings.append(contentsOf: MailQueries.pathBindings(path))
        case .noTrash: clauses.append("NOT " + Self.mailboxMatch(Self.role("trash")))
        case .from, .recipient: break
        }
    }

    private static func role(_ name: String) -> String {
        "lower(path) IN ('\(name)', '%5bgmail%5d/\(name)', '[gmail]/\(name)', '%5bgoogle%20mail%5d/\(name)')"
    }

    private static func mailboxMatch(_ condition: String) -> String {
        """
        EXISTS (SELECT 1 FROM boxes folder WHERE folder.account = b.account AND \(condition)
                AND (folder.box_id = m.mailbox OR EXISTS (
                    SELECT 1 FROM labels WHERE mailbox_id = folder.box_id AND message_id = m.rowid)))
        """
    }
}
