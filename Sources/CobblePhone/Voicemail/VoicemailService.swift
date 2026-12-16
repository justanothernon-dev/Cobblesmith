import Foundation
import SmithCore
import SmithIdentity
import SmithSQLite

/// Query filter options for `VoicemailService.list(_:)` and `VoicemailService.search(...)`.
public struct VoicemailListFilter: Sendable, Equatable {
    public let from: String?
    public let since: Date?
    public let before: Date?
    public let kind: VoicemailKind?
    public let mailbox: VoicemailMailboxFilter
    public let unreadOnly: Bool
    public let limit: Int
    public let cursor: PhoneCursor?

    public init(
        from: String? = nil,
        since: Date? = nil,
        before: Date? = nil,
        kind: VoicemailKind? = nil,
        mailbox: VoicemailMailboxFilter = .inbox,
        unreadOnly: Bool = false,
        limit: Int = VoicemailSchemaConstants.defaultLimit,
        cursor: PhoneCursor? = nil
    ) {
        self.from = from
        self.since = since
        self.before = before
        self.kind = kind
        self.mailbox = mailbox
        self.unreadOnly = unreadOnly
        self.limit = limit
        self.cursor = cursor
    }
}

/// Passive read-only macOS Voicemail service over `FaceTimeMessageStore-local.sqlitedb`.
public struct VoicemailService: Sendable {
    public let dataStoreURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode
    public let contactResolver: ContactResolver
    public let now: @Sendable () -> Date
    public let searchRowScanBudget: Int
    public let searchTranscriptDecodeBudget: Int

    public init(
        dataStoreURL: URL = VoicemailStorePaths.defaultDataStoreURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init,
        searchRowScanBudget: Int = VoicemailSchemaConstants.searchRowScanBudget,
        searchTranscriptDecodeBudget: Int = VoicemailSchemaConstants.searchTranscriptDecodeBudget
    ) {
        self.dataStoreURL = dataStoreURL
        self.environment = environment
        self.executionMode = executionMode
        self.contactResolver = contactResolver
        self.now = now
        self.searchRowScanBudget = searchRowScanBudget
        self.searchTranscriptDecodeBudget = searchTranscriptDecodeBudget
    }

    public func list(
        _ filter: VoicemailListFilter = VoicemailListFilter()
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        try Self.validateLimit(filter.limit)
        let sender = try senderMatch(filter.from)
        // `list` never loads or decodes transcript blobs in either view.
        let (rows, hasMore) = try read { reader in
            let query = try Self.query(for: filter, sender: sender, reader: reader)
            let rows = try reader.rows(query, limit: filter.limit + 1, includeTranscript: false)
            return (Array(rows.prefix(filter.limit)), rows.count > filter.limit)
        }
        let cursor = hasMore ? rows.last.map { PhoneCursor(rawTimestamp: $0.rawDate, rowPK: $0.rowPK).encode() } : nil
        let valid = rows.filter { $0.canonicalID != nil }
        let contacts = resolveSenders(valid)
        let items = valid.map { item($0, includeDetails: false, contacts: contacts) }
        let warnings = Self.malformedWarning(rows.count - valid.count)
        return page(items, nextCursor: cursor, warnings: warnings)
    }

    public func search(
        query: String,
        filter: VoicemailListFilter = VoicemailListFilter(),
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { throw PhoneErrors.usageError("The search query must not be empty.") }
        try Self.validateLimit(filter.limit)
        let sender = try senderMatch(filter.from)
        let rows = try read { reader in
            let sql = try Self.query(for: filter, sender: sender, reader: reader)
            return try reader.rows(sql, limit: searchRowScanBudget + 1, includeTranscript: true)
        }
        let contacts = resolveSenders(rows)
        var scan = VoicemailSearchScan(
            needle: needle, limit: filter.limit, rowBudget: searchRowScanBudget,
            decodeBudget: searchTranscriptDecodeBudget
        )
        for row in rows {
            let name = row.from.flatMap { contacts.names[$0] }
            guard scan.visit(row, displayName: name) else { break }
        }
        let items = scan.matches.map { match in
            let snippet = match.snippet.map { wrapUntrusted ? Self.fence($0) : $0 }
            return item(match.row, includeDetails: false, contacts: contacts, snippet: snippet)
        }
        var warnings = Self.malformedWarning(scan.malformed)
        if scan.corrupt > 0 {
            warnings.append("Skipped \(scan.corrupt) voicemail transcript(s) that could not be decoded.")
        }
        if scan.stoppedEarly {
            warnings.append("Search stopped at its scan budget before checking every Voicemail; "
                + "pass nextCursor to --cursor to resume.")
        }
        let cursor = (scan.stoppedEarly || scan.pageFull)
            ? scan.lastScanned.map { PhoneCursor(rawTimestamp: $0.rawDate, rowPK: $0.rowPK).encode() } : nil
        return page(items, nextCursor: cursor, warnings: warnings, stoppedEarly: scan.stoppedEarly)
    }

    public func get(
        id: String,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        let (row, canonical) = try record(id: id, includeTranscript: true)
        var warnings: [String] = []
        var transcriptText: String?
        if let blob = row.transcriptBlob {
            // Fail soft: a corrupt archive must not hide the Voicemail's metadata.
            if let decoded = try? VoicemailTranscriptDecoder.decode(data: blob, id: canonical) {
                transcriptText = wrapUntrusted ? Self.fence(decoded.text) : decoded.text
            } else {
                warnings.append("Voicemail transcript could not be decoded for \(canonical).")
            }
        }
        let item = item(row, includeDetails: true, contacts: resolveSenders([row]), transcript: transcriptText)
        return page([item], nextCursor: nil, warnings: warnings)
    }
}

/// Contact Resolution results keyed by raw `ZFROM` Handle.
struct VoicemailSenderContacts {
    var names: [String: String] = [:]
    var normalized: [String: String] = [:]
}

extension VoicemailService {
    var databaseURL: URL { VoicemailStorePaths.databaseURL(in: dataStoreURL) }

    static func fence(_ text: String) -> String {
        SmithContentFence.wrap(text, tag: VoicemailSchemaConstants.untrustedFenceTag)
    }

    static func validateLimit(_ limit: Int) throws {
        guard (1...VoicemailSchemaConstants.maxLimit).contains(limit) else {
            throw PhoneErrors.usageError("--limit must be between 1 and \(VoicemailSchemaConstants.maxLimit).")
        }
    }

    static func malformedWarning(_ count: Int) -> [String] {
        count > 0 ? ["Skipped \(count) voicemail row(s) with malformed ZRECORDUUID."] : []
    }

    public static func isValidID(_ raw: String) -> Bool {
        VoicemailSQLiteReader.uuidData(raw) != nil
    }

    func senderMatch(_ from: String?) throws -> ContactQueryMatch? {
        let trimmed = try from.map { raw -> String in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else {
                throw PhoneErrors.usageError("--from must not be empty.")
            }
            return cleaned
        }
        let access = environment.fullDiskAccessState(executionMode: executionMode)
        guard access == .granted else {
            throw PhoneErrors.fullDiskAccessRequired(domain: "Voicemail", status: access)
        }
        guard let trimmed else { return nil }
        return try ContactQueryMatcher(resolver: contactResolver).match(trimmed, channel: .phoneOrEmail)
    }

    /// Validates the UUID argument into 16 raw bytes and targets that one live (non-tombstoned) record.
    func record(id: String, includeTranscript: Bool) throws -> (VoicemailRawRow, String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let bytes = VoicemailSQLiteReader.uuidData(trimmed) else { throw PhoneErrors.invalidVoicemailID(id) }
        let row = try read { try $0.row(recordUUID: bytes, includeTranscript: includeTranscript) }
        guard let row, let canonical = row.canonicalID else {
            throw PhoneErrors.voicemailNotFound(trimmed.uppercased())
        }
        return (row, canonical)
    }

    func read<T>(_ body: (VoicemailSQLiteReader) throws -> T) throws -> T {
        try SmithSQLiteWALStore.shared(for: databaseURL).read(
            at: databaseURL, environment: environment, executionMode: executionMode,
            errors: PhoneErrors.voicemailWALStoreErrors
        ) { database in
            try body(VoicemailSQLiteReader(database: database, schema: try VoicemailSchemaResolver.resolve(database)))
        }
    }

    static func query(
        for filter: VoicemailListFilter, sender: ContactQueryMatch?, reader: VoicemailSQLiteReader
    ) throws -> VoicemailQuery {
        try VoicemailSchemaResolver.validate(filter, schema: reader.schema)
        var query = VoicemailQuery()
        if let bucket = VoicemailSchemaConstants.bucket(for: filter.mailbox),
           let expression = reader.schema.mailboxExpression {
            query.add("(\(expression)) = \(bucket)")
        }
        if let kind = filter.kind {
            let (clause, bindings) = reader.kindClause(kind)
            query.add(clause, bindings)
        }
        if filter.unreadOnly { query.add("m.ZISREAD = 0") }
        PhoneSQLHelpers.appendDateAndCursorClauses(
            dateColumn: "m.ZDATECREATED", since: filter.since, before: filter.before, cursor: filter.cursor,
            clauses: &query.clauses, bindings: &query.bindings
        )
        if let sender {
            let (clause, bindings) = reader.senderClause(
                keys: sender.handleKeys,
                fallback: sender.matchedContactCard ? nil : sender.fallbackNameOrHandleQuery
            )
            query.add(clause, bindings)
        }
        return query
    }

    /// Passive: denied or undetermined Contacts degrade to raw Handles without prompting.
    func resolveSenders(_ rows: [VoicemailRawRow]) -> VoicemailSenderContacts {
        let distinct = Array(Set(rows.compactMap(\.from).filter { !$0.isEmpty })).sorted()
        var contacts = VoicemailSenderContacts()
        for resolution in (try? contactResolver.resolveHandles(distinct)) ?? [] {
            contacts.names[resolution.rawHandle] = resolution.contact?.displayName
            contacts.normalized[resolution.rawHandle] = resolution.normalizedHandle
        }
        return contacts
    }

    func hasAudio(id: String, kind: VoicemailKind, fileType: String?) -> Bool {
        VoicemailAssetPath.hasDownloadableAudio(id: id, kind: kind, fileType: fileType, in: dataStoreURL)
    }

    func item(
        _ row: VoicemailRawRow, includeDetails: Bool, contacts: VoicemailSenderContacts,
        snippet: String? = nil, transcript: String? = nil
    ) -> VoicemailItem {
        let id = row.canonicalID ?? ""
        let handle = row.from ?? ""
        let cleanHandle: String
        if handle.isEmpty {
            cleanHandle = ""
        } else if let normalized = contacts.normalized[handle]?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !normalized.isEmpty {
            cleanHandle = normalized
        } else {
            cleanHandle = handle
        }
        let rowKind = VoicemailSchemaConstants.kind(provider: row.provider, messageType: row.messageType)
        return VoicemailItem(
            id: id,
            date: Date(timeIntervalSinceReferenceDate: row.rawDate),
            durationSeconds: row.duration,
            sender: PhoneParticipant(
                handle: cleanHandle,
                displayName: contacts.names[handle]
            ),
            kind: rowKind,
            mailbox: VoicemailSchemaConstants.mailbox(forBucket: row.mailboxBucket),
            unread: row.isRead.map { $0 == 0 },
            hasTranscript: row.hasTranscript,
            hasAudio: hasAudio(id: id, kind: rowKind, fileType: row.fileType),
            transcriptSnippet: snippet,
            callId: includeDetails ? row.callUUID.flatMap(VoicemailSQLiteReader.uuidString) : nil,
            recipient: includeDetails ? row.recipient : nil,
            transcript: transcript
        )
    }

    /// Line-1 `storeModifiedAt` plus the `>24h ago` warning lead the warnings, matching `CallsService`.
    func page<Item>(
        _ items: [Item], nextCursor: String?, warnings: [String], stoppedEarly: Bool = false
    ) -> SmithPage<PhoneOutcomeExtras, Item> {
        let storeModifiedAt = PhoneStoreDiagnostics.staleModifiedAt(of: databaseURL, now: now())
        let staleWarning = storeModifiedAt.map {
            [PhoneStoreDiagnostics.staleWarning(store: "voicemail", modifiedAt: $0)]
        } ?? []
        let all = staleWarning + warnings
        return SmithPage(
            outcome: SmithOutcome(nextCursor: nextCursor, warnings: all.isEmpty ? nil : all),
            extras: PhoneOutcomeExtras(storeModifiedAt: storeModifiedAt, stoppedEarly: stoppedEarly),
            results: items
        )
    }
}
