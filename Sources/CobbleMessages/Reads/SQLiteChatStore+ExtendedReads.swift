import Foundation
import SmithIdentity
import SmithSQLite

extension SQLiteChatStore {
    func conversationGuids(
        matchingHandles handles: Set<String>, normalize: @escaping @Sendable (String) -> String = { $0 }
    ) throws -> [String] {
        let keys = Set(handles.flatMap { HandleKeys.keys(normalize($0)) })
        guard !keys.isEmpty else { return [] }
        return try withReadOnlyDatabase { connection in
            let sql = """
                SELECT DISTINCT chat.guid
                FROM handle
                JOIN chat_handle_join ON chat_handle_join.handle_id = handle.ROWID
                JOIN chat ON chat.ROWID = chat_handle_join.chat_id
                WHERE
                """
            let ordered = keys.sorted()
            let placeholders = Self.placeholders(count: ordered.count)
            let bindings = ordered.map(SmithSQLiteValue.text)
            let exact = try Self.guids(connection, sql: sql + " handle.id IN (\(placeholders))", bindings: bindings)
            // Search alternate storage spellings too, so they cannot hide an ambiguous target.
            let aliases = try connection.withDeterministicStringPredicate(
                named: "cobble_matches_handle",
                match: { !keys.isDisjoint(with: HandleKeys.keys(normalize($0))) },
                {
                    let fallback = sql + " handle.id NOT IN (\(placeholders)) AND cobble_matches_handle(handle.id)"
                    return try Self.guids(connection, sql: fallback, bindings: bindings)
                }
            )
            return Set(exact + aliases).sorted()
        }
    }

    /// Mirrors the pinned Beeper backward history query, before its mapper skips action/scheduled rows.
    func oldestJoinDateBefore(conversationID: String, beforeRawDate: Int64?, limit: Int) throws -> Int64? {
        try withReadOnlyDatabase { connection in
            let bound = beforeRawDate == nil ? "" : "AND j.message_date < ?"
            let sql = """
                SELECT MIN(message_date) FROM (
                    SELECT j.message_date FROM chat_message_join j
                    JOIN message m ON m.ROWID = j.message_id
                    WHERE j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?) \(bound)
                    ORDER BY j.message_date DESC, j.message_id DESC LIMIT ?
                )
                """
            let bindings = [.text(conversationID)] + (beforeRawDate.map { [.integer($0)] } ?? [])
                + [SmithSQLiteValue.integer(Self.clampedInt64(limit))]
            return try connection.query(sql, bindings: bindings) { $0.int64(at: 0) }.first ?? nil
        }
    }

    func undatedConversationIDs(beforeRowID: Int64?, limit: Int) throws -> [(id: String, rowID: Int64)] {
        try withReadOnlyDatabase { connection in
            let hideDeleted = try connection.tables().contains("chat_recoverable_message_join")
                ? "AND NOT EXISTS (SELECT 1 FROM chat_recoverable_message_join WHERE chat_id = c.ROWID)" : ""
            let bound = beforeRowID == nil ? "" : "AND c.ROWID < ?"
            let sql = """
                SELECT c.guid, c.ROWID FROM chat c
                WHERE (SELECT MAX(j.message_date) FROM chat_message_join j WHERE j.chat_id = c.ROWID) IS NULL
                \(hideDeleted) \(bound)
                ORDER BY c.ROWID DESC LIMIT ?
                """
            let bindings = (beforeRowID.map { [SmithSQLiteValue.integer($0)] } ?? [])
                + [.integer(Self.clampedInt64(limit))]
            return try connection.query(sql, bindings: bindings) { row in
                (row.string(at: 0) ?? "", row.int64(at: 1) ?? 0)
            }
        }
    }

    // Beeper's history cursor is date-only. Recover rows tied at the bottom of a full page.
    func messageGuids(conversationID: String, rawDate: Int64) throws -> [String] {
        try withReadOnlyDatabase { connection in
            let sql = """
                SELECT message.guid FROM chat
                JOIN chat_message_join ON chat_message_join.chat_id = chat.ROWID
                JOIN message ON message.ROWID = chat_message_join.message_id
                WHERE chat.guid = ? AND chat_message_join.message_date = ?
                ORDER BY message.ROWID DESC
                """
            return try Self.guids(connection, sql: sql, bindings: [.text(conversationID), .integer(rawDate)])
        }
    }

    func messageDates(guids: [String], conversationID: String) throws -> [String: Date] {
        try withReadOnlyDatabase { connection in
            var dates: [String: Date] = [:]
            for offset in stride(from: 0, to: guids.count, by: 400) {
                let batch = guids[offset..<min(offset + 400, guids.count)]
                let placeholders = Self.placeholders(count: batch.count)
                let sql = """
                    SELECT m.guid, j.message_date FROM message m
                    JOIN chat_message_join j ON j.message_id = m.ROWID
                    WHERE j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?) AND m.guid IN (\(placeholders))
                    """
                let bindings = [SmithSQLiteValue.text(conversationID)] + batch.map(SmithSQLiteValue.text)
                try connection.forEachRow(sql, bindings: bindings) { row in
                    if let guid = row.string(at: 0), let date = row.int64(at: 1) {
                        dates[guid] = MessagesFormatting.cocoaDate(date)
                    }
                }
            }
            return dates
        }
    }

    /// Edits use Apple's edit-date index. Since retractions have no date index, probe
    /// the target Conversation's metadata or read retractions once for an unscoped catch-up.
    func historyChanges(
        since: Date,
        before: Date? = nil,
        conversationID: String? = nil
    ) throws -> [String: [String: Date]] {
        let bounds = NormalizedDateBounds(since: since, before: before)
        return try withReadOnlyDatabase { connection in
            let columns = try connection.columns(in: "message")
            var branches: [String] = []
            var bindings: [SmithSQLiteValue] = []
            if columns.contains("date_edited") {
                let predicates = Self.changePredicates(
                    column: "m.date_edited", bounds: bounds, conversationID: conversationID, into: &bindings
                )
                branches.append("""
                    SELECT j.chat_id, m.guid, m.date_edited AS changed
                    FROM message AS m
                    CROSS JOIN chat_message_join AS j ON j.message_id = m.ROWID
                    WHERE \(predicates)
                    """)
            }
            if columns.contains("date_retracted") {
                let retractions = conversationID == nil
                    ? "message AS m CROSS JOIN chat_message_join AS j ON j.message_id = m.ROWID"
                    : "chat_message_join AS j CROSS JOIN message AS m ON m.ROWID = j.message_id"
                let predicates = Self.changePredicates(
                    column: "m.date_retracted", bounds: bounds, conversationID: conversationID, into: &bindings
                )
                branches.append("""
                    SELECT j.chat_id, m.guid, m.date_retracted AS changed
                    FROM \(retractions)
                    WHERE \(predicates)
                    """)
            }
            guard !branches.isEmpty else { return [:] }
            let sql = """
                SELECT chat.guid, changes.guid, MAX(\(NormalizedDateBounds.normalized("changes.changed"))) FROM (
                    \(branches.joined(separator: "\nUNION ALL\n"))
                ) AS changes
                CROSS JOIN chat ON chat.ROWID = changes.chat_id
                GROUP BY chat.guid, changes.guid
                """
            var changes: [String: [String: Date]] = [:]
            try connection.forEachRow(sql, bindings: bindings) { row in
                if let chat = row.string(at: 0), let guid = row.string(at: 1), let date = row.int64(at: 2) {
                    changes[chat, default: [:]][guid] = MessagesFormatting.cocoaDate(date)
                }
            }
            return changes
        }
    }

    private static func changePredicates(
        column: String,
        bounds: NormalizedDateBounds,
        conversationID: String?,
        into bindings: inout [SmithSQLiteValue]
    ) -> String {
        var clauses = [bounds.predicate(column, into: &bindings)]
        if let conversationID {
            clauses.append("j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?)")
            bindings.append(.text(conversationID))
        }
        return clauses.joined(separator: " AND ")
    }

    private static func guids(
        _ connection: SmithSQLiteConnection, sql: String, bindings: [SmithSQLiteValue]
    ) throws -> [String] {
        try connection.query(sql, bindings: bindings) { $0.string(at: 0) }.compactMap { $0 }
    }
}

extension SQLiteChatStore {
    /// Each Conversation's latest original join date inside `[since, before)`, normalized to nanoseconds before
    /// the maximum so a legacy seconds row never outranks a newer nanoseconds row. Recently Deleted stays out.
    func windowActivity(since: Date?, before: Date) throws -> [ConversationActivity] {
        try withReadOnlyDatabase { connection in
            let joinColumns = try connection.columns(in: "chat_message_join")
            let dateColumn = joinColumns.contains("message_date") ? "j.message_date" : "m.date"
            let source = joinColumns.contains("message_date")
                ? "chat_message_join AS j"
                : "chat_message_join AS j CROSS JOIN message AS m ON m.ROWID = j.message_id"
            let hideDeleted = try connection.tables().contains("chat_recoverable_message_join")
                ? "AND NOT EXISTS (SELECT 1 FROM chat_recoverable_message_join r WHERE r.chat_id = j.chat_id)" : ""
            var bindings: [SmithSQLiteValue] = []
            let bounds = NormalizedDateBounds(since: since ?? Date(timeIntervalSinceReferenceDate: 0), before: before)
            let predicate = bounds.predicate(dateColumn, into: &bindings)
            let sql = """
                SELECT chat.guid, chat.ROWID, MAX(\(NormalizedDateBounds.normalized(dateColumn))) FROM \(source)
                CROSS JOIN chat ON chat.ROWID = j.chat_id
                WHERE \(predicate) \(hideDeleted)
                GROUP BY j.chat_id
                """
            return try connection.query(sql, bindings: bindings) { row -> ConversationActivity? in
                guard let guid = row.string(at: 0), let rowId = row.int64(at: 1), let raw = row.int64(at: 2) else {
                    return nil
                }
                return ConversationActivity(id: guid, rowId: rowId, latest: MessagesFormatting.cocoaDate(raw))
            }.compactMap { $0 }
        }
    }
}

/// A half-open `[since, before)` range matched against both `chat.db` date encodings: legacy Cocoa seconds
/// (`<= cocoaSecondsThreshold`) and current nanoseconds, so mixed-unit stores compare on one clock.
struct NormalizedDateBounds {
    let lowerNanoseconds: Int64
    let upperNanoseconds: Int64?
    let lowerSeconds: Int64
    let upperSeconds: Int64?

    init(since: Date, before: Date?) {
        lowerNanoseconds = max(1, MessagesFormatting.cocoaNanoseconds(since, rounding: .down))
        upperNanoseconds = before.map { MessagesFormatting.cocoaNanoseconds($0, rounding: .up) }
        // Rounded up: a legacy seconds row one second before a fractional --since stays outside the window.
        lowerSeconds = max(1, Int64(since.timeIntervalSinceReferenceDate.rounded(.up).clamped))
        upperSeconds = before.map { Int64($0.timeIntervalSinceReferenceDate.rounded(.up).clamped) }
    }

    /// SQL turning a raw date column into nanoseconds.
    static func normalized(_ column: String) -> String {
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        return "(CASE WHEN \(column) BETWEEN -\(threshold) AND \(threshold) THEN \(column) * 1000000000 "
            + "ELSE \(column) END)"
    }

    /// Two indexable ranges, one per encoding, so the column's own index still serves the lookup.
    func predicate(_ column: String, into bindings: inout [SmithSQLiteValue]) -> String {
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        var nanos = ["\(column) >= ?"]
        bindings.append(.integer(max(lowerNanoseconds, threshold + 1)))
        if let upperNanoseconds {
            nanos.append("\(column) < ?")
            bindings.append(.integer(upperNanoseconds))
        }
        var seconds = ["\(column) >= ?", "\(column) <= ?"]
        bindings.append(.integer(lowerSeconds))
        bindings.append(.integer(threshold))
        if let upperSeconds {
            seconds.append("\(column) < ?")
            bindings.append(.integer(upperSeconds))
        }
        return "((\(nanos.joined(separator: " AND "))) OR (\(seconds.joined(separator: " AND "))))"
    }
}

extension NormalizedDateBounds {
    /// A scalar subquery returning `select` from the newest matching row, comparing legacy seconds and nanosecond
    /// dates on one clock. Each encoding is its own `LIMIT 1` walk of the date index, so normalizing never sorts a
    /// whole Conversation. `predicate` bindings repeat once per branch.
    static func newestRowSQL(select: String, from: String, predicate: String, date: String, tie: String) -> String {
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        func branch(_ range: String, scaled: String) -> String {
            "SELECT * FROM (SELECT \(select) AS newest_pick, \(scaled) AS newest_date, \(tie) AS newest_tie "
                + "FROM \(from) WHERE \(predicate) AND \(range) ORDER BY \(date) DESC, \(tie) DESC LIMIT 1)"
        }
        let seconds = branch("\(date) <= \(threshold)", scaled: "\(date) * 1000000000")
        let nanoseconds = branch("\(date) > \(threshold)", scaled: date)
        return "(SELECT newest_pick FROM (\(seconds) UNION ALL \(nanoseconds)) "
            + "ORDER BY newest_date DESC, newest_tie DESC LIMIT 1)"
    }
}

private extension Double {
    /// Keeps extreme dates inside `Int64` so a far-future bound never traps.
    var clamped: Double { Swift.min(Swift.max(self, -9_000_000_000_000_000_000), 9_000_000_000_000_000_000) }
}
