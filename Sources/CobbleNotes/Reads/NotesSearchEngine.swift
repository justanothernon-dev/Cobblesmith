// Search scan budgets and three-state link status adapted from mattt/iMCP at
// 7afac2669d005fa37351c498ec8bdf04e9d1b7c5 (MIT License, Copyright 2025 Mattt). Inline hashtag and
// note-link attachment handling adapted from sweetrb/apple-notes-mcp at
// 9afde30ad9e656059732df0fb6c9adc1482e5ee6 (MIT License, Copyright (c) 2025 Rob Sweet).

import Foundation
import SmithCore
import SmithSQLite

extension NotesSQLiteReader {
    static let hashtagUTI = "com.apple.notes.inlinetextattachment.hashtag"
    static let linkUTI = "com.apple.notes.inlinetextattachment.link"

    /// A note's stored body bytes, or `nil` for a note with an empty body. Callers refuse **Locked Notes**
    /// before asking.
    func noteData(for notePrimaryKey: Int64) throws -> Data? {
        let data = try snapshot.query(
            "SELECT ZDATA AS data FROM \(NotesSchema.noteDataTable) WHERE ZNOTE = ? LIMIT 1",
            [.integer(notePrimaryKey)]
        ).first?.data("data")
        return data.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A stored body rendered with its inline hashtag and link attachments resolved, or `nil` when it
    /// cannot be decoded.
    func renderedBody(
        _ data: Data, for notePrimaryKey: Int64, tables: [String: [[String]]] = [:],
        attachments: [NotesAttachmentRow] = []
    ) throws -> NotesRenderedBody? {
        var hashtags: [String: String] = [:]
        var links: [String: (url: String, text: String)] = [:]
        for row in try inlineRows(for: notePrimaryKey) {
            guard let identifier = row.string("identifier") else { continue }
            let text = row.string("alt") ?? ""
            let token = row.string("token") ?? ""
            switch row.string("uti") {
            case Self.hashtagUTI: hashtags[identifier] = text.isEmpty ? "#" + token.lowercased() : text
            case Self.linkUTI where !token.isEmpty: links[identifier] = (url: token, text: text)
            default: break
            }
        }
        // A link preview card is an attachment whose row carries the URL.
        for attachment in attachments where attachment.typeUTI == "public.url" {
            guard let url = attachment.urlString, !url.isEmpty else { continue }
            links[attachment.identifier] = (url: url, text: attachment.title ?? "")
        }
        return try? NotesMarkdownRenderer.render(
            gzippedNoteData: data, tablesByAttachmentId: tables,
            inlineHashtagsByAttachmentId: hashtags, inlineLinksByAttachmentId: links
        )
    }

    /// Resolves body links: a note-to-note link is `found` or `missing` among the permitted live notes, and
    /// any other link is `unknown`.
    func linkItems(_ links: [(url: String, text: String)]) throws -> [NotesLinkItem] {
        var seen: Set<String> = []
        let unique = links.filter { seen.insert($0.url).inserted }
        let targets = Set(unique.compactMap { Self.noteLinkTarget($0.url) })
        var found: Set<String> = []
        if !targets.isEmpty {
            let wanted = targets.sorted()
            let rows = try snapshot.query("""
                SELECT n.ZIDENTIFIER AS identifier FROM \(NotesSchema.objectTable) n
                WHERE n.Z_ENT = \(schema.entity("ICNote")) AND \(schema.visibleNote("n"))
                  AND \(schema.sql(.noteAccount, "n")) IN \(Self.inList(scope.primaryKeys))
                  AND UPPER(n.ZIDENTIFIER) IN (\(wanted.map { _ in "?" }.joined(separator: ",")))
                """, wanted.map { .text($0) })
            found = Set(rows.compactMap { $0.string("identifier")?.uppercased() })
        }
        return unique.map { link in
            let text = link.text.isEmpty ? nil : link.text
            guard let target = Self.noteLinkTarget(link.url) else {
                return NotesLinkItem(kind: "web", url: link.url, text: text, status: "unknown")
            }
            return NotesLinkItem(
                kind: "note", url: link.url, text: text, targetNoteId: target,
                status: found.contains(target) ? "found" : "missing"
            )
        }
    }

    /// The uppercased note identifier inside `applenotes://showNote?identifier=<UUID>`,
    /// `applenotes:note/<UUID>`, or `applenotes://note/<UUID>`.
    static func noteLinkTarget(_ url: String) -> String? {
        guard let components = URLComponents(string: url),
              components.scheme?.lowercased() == "applenotes" else { return nil }
        let host = components.host?.lowercased()
        if host == "shownote" {
            let identifier = components.queryItems?.first { $0.name.lowercased() == "identifier" }?.value
            return identifier.flatMap { $0.isEmpty ? nil : $0.uppercased() }
        }
        if host == "note" {
            let candidate = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .split(separator: "/").first.map(String.init) ?? ""
            return candidate.isEmpty ? nil : candidate.uppercased()
        }
        let path = components.path
        let lowerPath = path.lowercased()
        if lowerPath.hasPrefix("note/") || lowerPath.hasPrefix("/note/") {
            let dropCount = lowerPath.hasPrefix("/note/") ? 6 : 5
            let candidate = path.dropFirst(dropCount).split(separator: "/").first.map(String.init) ?? ""
            return candidate.isEmpty ? nil : candidate.uppercased()
        }
        return nil
    }

    private func inlineRows(for notePrimaryKey: Int64) throws -> [NotesSQLRow] {
        guard schema.has(.inlineNote), schema.has(.inlineTypeUTI) else { return [] }
        return try snapshot.query("""
            SELECT i.ZIDENTIFIER AS identifier, \(schema.sql(.inlineTypeUTI, "i")) AS uti,
                   \(schema.sql(.altText, "i")) AS alt, \(schema.sql(.tokenIdentifier, "i")) AS token
            FROM \(NotesSchema.objectTable) i
            WHERE i.Z_ENT = \(schema.entity("ICInlineAttachment")) AND \(schema.sql(.inlineNote, "i")) = ?
              AND \(schema.live("i"))
            """, [.integer(notePrimaryKey)])
    }
}

/// **Note** listing, SQL-prefiltered and body-verified under scan budgets, and **Note Tag** listing.
struct NotesSearchEngine {
    let reader: NotesSQLiteReader

    private struct Scan {
        var scanned = 0
        var decoded = 0
        var unreadable = 0
        var decodeCapReached = false
        var last: NotesNoteRow?
    }

    private var schema: NotesSchema { reader.schema }

    /// Rows to fetch for one page: one past the scan budget when a content filter may reject rows, else one past
    /// the page.
    static func rowFetchLimit(_ query: NotesListQuery) -> Int {
        let scanLimit = max(1, query.metadataScanLimit)
        let page = min(max(query.limit, 1), NotesListQuery.maxLimit)
        return (query.filtersContent ? scanLimit : min(page, scanLimit)) + 1
    }

    func list(_ query: NotesListQuery) throws -> SmithPage<NotesListOutcomeExtras, NoteReadItem> {
        let accounts = try reader.scope.selection(query.account)
        let limit = min(max(query.limit, 1), NotesListQuery.maxLimit)
        let scanLimit = max(1, query.metadataScanLimit)
        let text = query.query?.trimmingCharacters(in: .whitespacesAndNewlines)
        var filter = NotesNoteFilter(accountKeys: accounts.map(\.primaryKey), limit: Self.rowFetchLimit(query))
        filter.folderKeys = try query.folder.map { try reader.folderKeys(matching: $0, in: accounts) }
        if !query.includeTrashed { filter.excludedFolderKeys = reader.trashFolderKeys }
        filter.pinnedOnly = query.pinnedOnly
        filter.unlockedOnly = query.unlockedOnly
        filter.updatedAfter = query.updatedAfter
        filter.cursor = try NotesCursor.decode(query.cursor)
        filter.matchText = text
        filter.conditions = prefilters(for: query)

        let rows = try reader.noteRows(filter)
        var scan = Scan()
        var results: [NoteReadItem] = []
        for row in rows.prefix(scanLimit) where results.count < limit {
            let matched = try matches(row, query: query, text: text ?? "", scan: &scan)
            if scan.decodeCapReached { break }
            scan.scanned += 1
            scan.last = row
            guard matched else { continue }
            // A caller passes --if-revision only after reading the Note with get.
            var item = reader.item(for: row)
            item.revision = nil
            results.append(item)
        }
        var warnings: [String] = []
        if scan.unreadable > 0 {
            warnings.append("Skipped \(scan.unreadable) Note(s) whose body could not be decoded.")
        }
        let scanCapReached = scan.scanned == scanLimit && rows.count > scanLimit && results.count < limit
        if scanCapReached { warnings.append("Reached metadata scan limit (\(scanLimit)).") }
        if scan.decodeCapReached {
            warnings.append("Reached content decode limit (\(max(0, query.contentDecodeLimit))).")
        }
        return SmithPage(
            outcome: SmithOutcome(
                nextCursor: scan.scanned < rows.count ? scan.last?.cursor.encoded : nil, warnings: warnings
            ),
            extras: NotesListOutcomeExtras(
                stoppedEarly: scanCapReached || scan.decodeCapReached,
                scannedCount: query.filtersContent ? scan.scanned : nil, unreadableCount: scan.unreadable
            ),
            results: results
        )
    }

    func tags(account: String?) throws -> SmithPage<EmptyOutcomeExtras, NotesTagItem> {
        let accounts = try reader.scope.selection(account)
        var taggedNotes: [String: Set<Int64>] = [:]
        var accountLabels: [String: Set<String>] = [:]
        let trash = Set(reader.trashFolderKeys)
        for row in try tagRows(accountKeys: accounts.map(\.primaryKey)) {
            guard let note = row.int64("pk"), row.int64("folder").map(trash.contains) != true else { continue }
            let alt = row.string("alt") ?? ""
            let spelled = alt.isEmpty ? "#" + (row.string("token") ?? "").lowercased() : alt
            let tag = NotesMarkdownRenderer.normalizedTag(spelled).folding(options: .caseInsensitive, locale: nil)
            guard !tag.isEmpty else { continue }
            taggedNotes[tag, default: []].insert(note)
            let label = reader.scope.account(primaryKey: row.int64("account"))?.label ?? ""
            accountLabels[tag, default: []].insert(label)
        }
        var items: [NotesTagItem] = []
        for (tag, notes) in taggedNotes {
            let labels: [String] = (accountLabels[tag] ?? []).sorted()
            items.append(NotesTagItem(tag: tag, noteCount: notes.count, accounts: labels))
        }
        items.sort { first, second in
            first.noteCount == second.noteCount ? first.tag < second.tag : first.noteCount > second.noteCount
        }
        return SmithPage(outcome: SmithOutcome(total: items.count), results: items)
    }

    /// Every live hashtag row of the unlocked **Notes** in these accounts. No body is read.
    private func tagRows(accountKeys: [Int64]) throws -> [NotesSQLRow] {
        guard schema.has(.inlineNote), schema.has(.inlineTypeUTI) else { return [] }
        return try reader.snapshot.query("""
            SELECT DISTINCT n.Z_PK AS pk, \(schema.sql(.altText, "t")) AS alt,
                   \(schema.sql(.tokenIdentifier, "t")) AS token,
                   \(schema.sql(.noteAccount, "n")) AS account, \(schema.sql(.noteFolder, "n")) AS folder
            FROM \(NotesSchema.objectTable) t
            JOIN \(NotesSchema.objectTable) n ON n.Z_PK = \(schema.sql(.inlineNote, "t"))
            WHERE \(schema.sql(.inlineTypeUTI, "t")) = '\(NotesSQLiteReader.hashtagUTI)'
              AND t.Z_ENT = \(schema.entity("ICInlineAttachment")) AND n.Z_ENT = \(schema.entity("ICNote"))
              AND \(schema.live("t")) AND \(schema.visibleNote("n"))
              AND COALESCE(\(schema.sql(.locked, "n")), 0) = 0
              AND \(schema.sql(.noteAccount, "n")) IN \(NotesSQLiteReader.inList(accountKeys))
            """)
    }

    // MARK: - Body verification

    private func needsBody(_ query: NotesListQuery) -> Bool {
        if query.tag != nil || query.hasFeature == .links { return true }
        return query.hasFeature == .checklists && !schema.has(.hasChecklist)
    }

    private func matches(
        _ row: NotesNoteRow, query: NotesListQuery, text: String, scan: inout Scan
    ) throws -> Bool {
        let matchesMetadata = text.isEmpty || row.matchesText
        if matchesMetadata, !needsBody(query) { return true }
        // A Locked Note is judged on its metadata alone; its body is never read.
        guard !row.isLocked else { return false }
        guard scan.decoded < max(0, query.contentDecodeLimit) else {
            scan.decodeCapReached = true
            return false
        }
        scan.decoded += 1
        let attachments = query.hasFeature == .links
            ? try reader.attachmentRows(for: row.primaryKey, includeMergeable: false) : []
        guard let data = try reader.noteData(for: row.primaryKey) else { return false }
        guard let body = try reader.renderedBody(data, for: row.primaryKey, attachments: attachments) else {
            scan.unreadable += 1
            return false
        }
        if let tag = query.tag, !body.inlineHashtags.contains(NotesMarkdownRenderer.normalizedTag(tag)) {
            return false
        }
        if query.hasFeature == .links, body.inlineLinks.isEmpty { return false }
        if query.hasFeature == .checklists, body.checklists.isEmpty { return false }
        return matchesMetadata
            || body.plainText.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    // MARK: - SQL prefilters

    private func prefilters(for query: NotesListQuery) -> [NotesSQLFragment] {
        var conditions: [NotesSQLFragment] = []
        if let tag = query.tag {
            conditions.append(inlineCondition(uti: NotesSQLiteReader.hashtagUTI, tag: tag))
        }
        let uti = schema.sql(.typeUTI, "a")
        switch query.hasFeature {
        case .tables:
            conditions.append(attachmentCondition("\(uti) = '\(NotesAttachmentRow.tableUTI)'"))
        case .attachments:
            conditions.append(attachmentCondition("COALESCE(\(uti), '') != '\(NotesAttachmentRow.tableUTI)'"))
        case .drawings:
            conditions.append(attachmentCondition(
                "\(uti) IN ('com.apple.drawing', 'com.apple.drawing.2', 'com.apple.paper')"
            ))
        case .audio:
            conditions.append(attachmentCondition("(\(uti) LIKE '%audio%' OR \(uti) = 'public.mp3')"))
        case .checklists where schema.has(.hasChecklist):
            conditions.append(NotesSQLFragment(sql: "COALESCE(\(schema.sql(.hasChecklist, "n")), 0) != 0"))
        case .links, .checklists, .none:
            // Most links are URL runs stored only in the body, so candidates are verified there.
            break
        }
        return conditions
    }

    private func attachmentCondition(_ predicate: String) -> NotesSQLFragment {
        NotesSQLFragment(sql: """
            EXISTS (SELECT 1 FROM \(NotesSchema.objectTable) a
                    WHERE a.Z_ENT = \(schema.entity("ICAttachment"))
                      AND \(schema.sql(.attachmentNote, "a")) = n.Z_PK AND \(schema.live("a")) AND \(predicate))
            """)
    }

    /// Notes holding an inline attachment row of one kind, narrowed to one tag when its text is ASCII.
    private func inlineCondition(uti: String, tag: String? = nil) -> NotesSQLFragment {
        guard schema.has(.inlineNote), schema.has(.inlineTypeUTI) else { return NotesSQLFragment(sql: "0") }
        var fragment = NotesSQLFragment(sql: """
            EXISTS (SELECT 1 FROM \(NotesSchema.objectTable) i
                    WHERE i.Z_ENT = \(schema.entity("ICInlineAttachment"))
                      AND \(schema.sql(.inlineNote, "i")) = n.Z_PK AND \(schema.live("i"))
                      AND \(schema.sql(.inlineTypeUTI, "i")) = '\(uti)'
            """)
        let normalized = tag.map(NotesMarkdownRenderer.normalizedTag) ?? ""
        // SQLite folds case for ASCII only, so other tags are matched after the body is decoded.
        if !normalized.isEmpty, normalized.allSatisfy(\.isASCII) {
            fragment.sql += """
                 AND (LOWER(\(schema.sql(.altText, "i"))) = ? OR LOWER(\(schema.sql(.tokenIdentifier, "i"))) = ?)
                """
            fragment.bindings = [.text("#" + normalized), .text(normalized)]
        }
        fragment.sql += ")"
        return fragment
    }
}
