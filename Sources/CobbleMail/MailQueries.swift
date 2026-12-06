import Foundation
import SmithSQLite

/// All metadata queries start at boxes, the intersection of the configured grant and the index.
struct MailQueries {
    let database: SmithSQLiteConnection
    let accounts: SmithSQLiteValue
    let addressesByAlias: [String: [String]]

    init(database: SmithSQLiteConnection, accounts: MailAccounts) throws {
        self.database = database
        self.accounts = .blob(try JSONEncoder().encode(accounts.mapping))
        addressesByAlias = accounts.addresses
    }

    static func discoveredAccountIDs(in database: SmithSQLiteConnection) throws -> [String] {
        try database.query("""
        SELECT DISTINCT substr(location, 1, instr(location, '/') - 1) AS account_id
        FROM (SELECT substr(url, instr(url, '://') + 3) AS location FROM mailboxes WHERE instr(url, '://') > 1)
        WHERE instr(location, '/') > 1 ORDER BY account_id
        """) { $0.string("account_id") ?? "" }.filter { !$0.isEmpty }
    }

    private static let scopedBoxes = """
    WITH mailbox_urls AS (
        SELECT rowid AS box_id, source, total_count, unread_count,
               substr(url, instr(url, '://') + 3) AS location
        FROM mailboxes WHERE instr(url, '://') > 1
    ), boxes AS (
        SELECT key AS account, value AS account_id, box_id, source, total_count, unread_count,
               substr(location, instr(location, '/') + 1) AS path
        FROM mailbox_urls JOIN json_each(CAST(? AS TEXT))
          ON value = substr(location, 1, instr(location, '/') - 1) COLLATE NOCASE
    )
    """

    func query<T>(_ sql: String, _ bindings: [SmithSQLiteValue] = [],
                  map: (SmithSQLiteRow) throws -> T) throws -> [T] {
        try database.query(Self.scopedBoxes + "\n" + sql, bindings: [accounts] + bindings, map: map)
    }

    func newest() throws -> Double? {
        try query("SELECT MAX(date_received) FROM boxes JOIN messages ON mailbox = box_id") { $0.double(at: 0) }
            .first ?? nil
    }

    func accountItems() throws -> [MailAccountItem] {
        try query("SELECT DISTINCT account, account_id FROM boxes ORDER BY account") {
            let alias = $0.string("account") ?? ""
            let addresses = addressesByAlias[alias] ?? []
            return MailAccountItem(account: alias, accountId: $0.string("account_id") ?? "",
                                   addresses: addresses.isEmpty ? nil : addresses)
        }
    }

    func mailboxes(path: String?) throws -> [MailboxItem] {
        let condition = path == nil ? "" : " WHERE " + Self.pathCondition
        let bindings = path.map(Self.pathBindings) ?? []
        return try query("SELECT * FROM boxes" + condition + " ORDER BY account, path", bindings) { row in
            let path = row.string("path") ?? ""
            return MailboxItem(account: row.string("account") ?? "", path: path.removingPercentEncoding ?? path,
                               kind: row.int64("source") == nil ? "physical" : "label",
                               totalCount: row.int("total_count") ?? 0, unreadCount: row.int("unread_count") ?? 0)
        }
    }

    static let pathCondition = "path COLLATE NOCASE IN (?, ?)"

    // Mail stores decomposed paths. Also accept composed paths originating from other providers.
    static func pathBindings(_ path: String) -> [SmithSQLiteValue] {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        return [path.decomposedStringWithCanonicalMapping, path.precomposedStringWithCanonicalMapping].map {
            .text($0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0)
        }
    }

    func threads(limit: Int?) throws -> [MailThreadItem] {
        try query("""
        SELECT account, CASE WHEN conversation_id != 0 THEN CAST(conversation_id AS TEXT)
               ELSE 'email:' || m.rowid END AS thread_id, COUNT(*) AS emails, MAX(date_received) AS newest
        FROM boxes JOIN messages m ON m.mailbox = box_id WHERE (flags & 2) = 0
        GROUP BY account, thread_id ORDER BY newest DESC, account, thread_id LIMIT ?
        """, [.integer(Int64(limit ?? -1))]) { row in
            MailThreadItem(account: row.string("account") ?? "", threadId: row.string("thread_id") ?? "",
                           emailCount: row.int("emails") ?? 0,
                           newestDateReceived: row.double("newest").map(Date.init(timeIntervalSince1970:)))
        }
    }

    /// Emails above their Mail Account's watermark, oldest first, for the body index.
    func bodyIndexEmails(after watermarks: [String: Int64], limit: Int) throws -> [MailEmailItem] {
        try bodyIndexEmails(where: """
        m.rowid > coalesce((SELECT mark.value FROM json_each(CAST(? AS TEXT)) mark
                            WHERE mark.key = lower(b.account_id)), 0)
        """, [.blob(try JSONEncoder().encode(watermarks)), .integer(Int64(limit))])
    }

    func bodyIndexEmails(rowIDs: [Int64]) throws -> [MailEmailItem] {
        try bodyIndexEmails(where: "m.rowid IN (SELECT value FROM json_each(CAST(? AS TEXT)))",
                            [.blob(try JSONEncoder().encode(rowIDs)), .integer(-1)])
    }

    private func bodyIndexEmails(where condition: String, _ bindings: [SmithSQLiteValue]) throws -> [MailEmailItem] {
        try query("""
        SELECT b.account, b.account_id, b.path, m.rowid AS id, g.message_id_header AS header
        FROM boxes b JOIN messages m ON m.mailbox = b.box_id
        LEFT JOIN message_global_data g ON g.rowid = m.global_message_id
        WHERE \(condition) ORDER BY m.rowid LIMIT ?
        """, bindings) { row in
            MailEmailItem(
                rowID: row.int64("id") ?? 0, accountID: row.string("account_id") ?? "",
                mailboxPath: row.string("path") ?? "", account: row.string("account") ?? "", emailId: "",
                internetMessageId: row.string("header").map(MailMessageContent.normalizedMessageID),
                subject: nil, summary: nil, dateReceived: nil, unread: nil, flagged: nil, recipients: nil
            )
        }
    }

    func attachments(for rowID: Int64) throws -> [MailIndexedAttachment] {
        try query("""
        SELECT a.attachment_id, a.name FROM boxes JOIN messages m ON m.mailbox = box_id
        JOIN attachments a ON a.message = m.rowid WHERE m.rowid = ? ORDER BY a.rowid
        """, [.integer(rowID)]) { row in
            MailIndexedAttachment(part: row.string("attachment_id") ?? "", name: row.string("name") ?? "")
        }
    }

    func emails(_ predicate: MailPredicate, version: String, ascending: Bool = false,
                limit: Int? = nil, offset: Int = 0) throws -> [MailEmailItem] {
        let direction = ascending ? "ASC" : "DESC"
        return try query("""
        SELECT b.account, b.account_id, b.path, m.rowid AS id, m.flags, m.date_received,
               nullif(coalesce(m.subject_prefix, '') || coalesce(s.subject, ''), '') AS subject,
               a.address AS sender, nullif(a.comment, '') AS sender_name,
               g.message_id_header AS header, nullif(su.summary, '') AS summary,
               (SELECT json_group_array(json_object('handle', raddr.address, 'name', nullif(raddr.comment, ''))
                                        ORDER BY r.type, r.position)
                FROM recipients r JOIN addresses raddr ON raddr.rowid = r.address WHERE r.message = m.rowid) AS people
        FROM boxes b JOIN messages m ON m.mailbox = b.box_id
        LEFT JOIN subjects s ON s.rowid = m.subject
        LEFT JOIN addresses a ON a.rowid = m.sender
        LEFT JOIN summaries su ON su.rowid = m.summary
        LEFT JOIN message_global_data g ON g.rowid = m.global_message_id
        WHERE \(predicate.sql) ORDER BY m.date_received \(direction), m.rowid \(direction) LIMIT ? OFFSET ?
        """, predicate.bindings + [.integer(Int64(limit ?? -1)), .integer(Int64(offset))]) { row in
            let flags = row.int64("flags") ?? 0
            let participants = try JSONDecoder().decode([MailParticipant].self, from: row.data("people") ?? Data())
            let id = row.int64("id") ?? 0
            return MailEmailItem(
                rowID: id, accountID: row.string("account_id") ?? "", mailboxPath: row.string("path") ?? "",
                account: row.string("account") ?? "", emailId: "\(version):\(id)",
                internetMessageId: row.string("header").map(MailMessageContent.normalizedMessageID),
                subject: row.string("subject"), summary: row.string("summary"),
                dateReceived: row.double("date_received").map(Date.init(timeIntervalSince1970:)),
                unread: flags & 1 == 0 ? true : nil, flagged: flags & 16 != 0 ? true : nil,
                sender: row.string("sender").map {
                    MailParticipant(handle: $0, displayName: row.string("sender_name"))
                },
                recipients: participants.isEmpty ? nil : participants
            )
        }
    }
}
