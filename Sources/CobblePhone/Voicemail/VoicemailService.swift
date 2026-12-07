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
    public let view: OutputView

    public init(
        from: String? = nil,
        since: Date? = nil,
        before: Date? = nil,
        kind: VoicemailKind? = nil,
        mailbox: VoicemailMailboxFilter = .inbox,
        unreadOnly: Bool = false,
        limit: Int = VoicemailSchemaConstants.defaultLimit,
        cursor: PhoneCursor? = nil,
        view: OutputView = .summary
    ) {
        self.from = from
        self.since = since
        self.before = before
        self.kind = kind
        self.mailbox = mailbox
        self.unreadOnly = unreadOnly
        self.limit = limit
        self.cursor = cursor
        self.view = view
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
        let items = valid.map { item($0, view: filter.view, contacts: contacts) }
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
            return item(match.row, view: filter.view, contacts: contacts, snippet: snippet)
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
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailItem> {
        let (row, canonical) = try record(id: id, includeTranscript: view == .full)
        var warnings: [String] = []
        var inline: VoicemailInlineTranscript?
        if view == .full, let blob = row.transcriptBlob {
            // Fail soft: a corrupt archive must not hide the Voicemail's metadata.
            if let decoded = try? VoicemailTranscriptDecoder.decode(data: blob, id: canonical) {
                inline = VoicemailInlineTranscript(
                    text: wrapUntrusted ? Self.fence(decoded.text) : decoded.text,
                    confidence: decoded.confidence,
                    segments: Self.segments(decoded, wrapUntrusted: wrapUntrusted),
                    segmentsTruncated: decoded.segmentsTruncated
                )
                if decoded.segmentsTruncated { warnings.append(Self.truncatedWarning) }
            } else {
                warnings.append("Voicemail transcript could not be decoded for \(canonical).")
            }
        }
        let item = item(row, view: view, contacts: resolveSenders([row]), transcript: inline)
        return page([item], nextCursor: nil, warnings: warnings)
    }

    public func transcript(
        id: String,
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<PhoneOutcomeExtras, VoicemailTranscriptItem> {
        let (row, canonical) = try record(id: id, includeTranscript: true)
        guard let blob = row.transcriptBlob, !blob.isEmpty else {
            throw PhoneErrors.transcriptUnavailable(
                id: canonical, hasAudio: hasAudio(id: canonical, fileType: row.fileType)
            )
        }
        let decoded = try VoicemailTranscriptDecoder.decode(data: blob, id: canonical)
        let full = view == .full
        let item = VoicemailTranscriptItem(
            id: canonical,
            text: wrapUntrusted ? Self.fence(decoded.text) : decoded.text,
            characters: decoded.text.count,
            confidence: decoded.confidence,
            segments: full ? Self.segments(decoded, wrapUntrusted: wrapUntrusted) : nil,
            segmentsTruncated: full ? decoded.segmentsTruncated : nil
        )
        let warnings = full && decoded.segmentsTruncated ? [Self.truncatedWarning] : []
        return page([item], nextCursor: nil, warnings: warnings)
    }
}

/// Contact Resolution results keyed by raw `ZFROM` Handle.
struct VoicemailSenderContacts {
    var names: [String: String] = [:]
    var normalized: [String: String] = [:]
}

extension VoicemailService {
    static let truncatedWarning = "Transcript truncated at 2,000 segments."
    private static let store = SmithSQLiteWALStore()

    var databaseURL: URL { VoicemailStorePaths.databaseURL(in: dataStoreURL) }

    static func fence(_ text: String) -> String {
        SmithContentFence.wrap(text, tag: VoicemailSchemaConstants.untrustedFenceTag)
    }

    static func segments(_ decoded: DecodedVoicemailTranscript, wrapUntrusted: Bool) -> [VoicemailTranscriptSegment] {
        guard wrapUntrusted else { return decoded.segments }
        return decoded.segments.map { VoicemailTranscriptSegment(text: fence($0.text), confidence: $0.confidence) }
    }

    static func validateLimit(_ limit: Int) throws {
        guard (1...VoicemailSchemaConstants.maxLimit).contains(limit) else {
            throw PhoneErrors.usageError("--limit must be between 1 and \(VoicemailSchemaConstants.maxLimit).")
        }
    }

    static func malformedWarning(_ count: Int) -> [String] {
        count > 0 ? ["Skipped \(count) voicemail row(s) with malformed ZRECORDUUID."] : []
    }

    func senderMatch(_ from: String?) throws -> ContactQueryMatch? {
        guard let from = from?.trimmingCharacters(in: .whitespacesAndNewlines), !from.isEmpty else { return nil }
        return try ContactQueryMatcher(resolver: contactResolver).match(from, channel: .phoneOrEmail)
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
        let errors = SmithSQLiteWALStoreErrors(
            fullDiskAccessRequired: { PhoneErrors.fullDiskAccessRequired(domain: "Voicemail", status: $0) },
            notReady: { PhoneErrors.voicemailStoreNotReady() },
            busy: { PhoneErrors.voicemailStoreBusy() }
        )
        return try Self.store.read(
            at: databaseURL, environment: environment, executionMode: executionMode, errors: errors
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
        if let since = filter.since { query.add("m.ZDATECREATED >= ?", [.real(since.timeIntervalSinceReferenceDate)]) }
        if let before = filter.before {
            query.add("m.ZDATECREATED < ?", [.real(before.timeIntervalSinceReferenceDate)])
        }
        if let cursor = filter.cursor {
            query.add("(m.ZDATECREATED < ? OR (m.ZDATECREATED = ? AND m.Z_PK < ?))",
                      [.real(cursor.rawTimestamp), .real(cursor.rawTimestamp), .integer(cursor.rowPK)])
        }
        if let sender {
            let (clause, bindings) = reader.senderClause(
                keys: sender.handleKeys, fallback: sender.fallbackNameOrHandleQuery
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

    /// Stats `Assets/<2-hex>/<UUID>.<ZFILETYPE>` (exact, lower, and upper extension) without reading audio.
    func hasAudio(id: String, fileType: String?) -> Bool {
        guard let fileType, (1...8).contains(fileType.count),
              fileType.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        let directory = VoicemailStorePaths.assetsDirectoryURL(in: dataStoreURL)
            .appendingPathComponent(String(id.prefix(2)), isDirectory: true)
        var seen: Set<String> = []
        for ext in [fileType, fileType.lowercased(), fileType.uppercased()] where seen.insert(ext).inserted {
            var info = stat()
            let path = directory.appendingPathComponent("\(id).\(ext)").path
            if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 { return true }
        }
        return false
    }

    func item(
        _ row: VoicemailRawRow, view: OutputView, contacts: VoicemailSenderContacts,
        snippet: String? = nil, transcript: VoicemailInlineTranscript? = nil
    ) -> VoicemailItem {
        let full = view == .full
        let id = row.canonicalID ?? ""
        let handle = row.from ?? ""
        return VoicemailItem(
            id: id,
            date: Date(timeIntervalSinceReferenceDate: row.rawDate),
            modifiedAt: row.rawModified.map(Date.init(timeIntervalSinceReferenceDate:)),
            duration: max(0, row.duration),
            sender: PhoneParticipant(
                handle: handle,
                normalizedHandle: full ? contacts.normalized[handle] : nil,
                displayName: contacts.names[handle]
            ),
            kind: VoicemailSchemaConstants.kind(provider: row.provider, messageType: row.messageType),
            mailbox: VoicemailSchemaConstants.mailbox(forBucket: row.mailboxBucket),
            unread: row.isRead.map { $0 == 0 },
            hasTranscript: row.hasTranscript,
            hasAudio: hasAudio(id: id, fileType: row.fileType),
            transcriptSnippet: snippet,
            fileType: full ? row.fileType : nil,
            mimeType: full ? VoicemailSchemaConstants.mimeType(forFileType: row.fileType) : nil,
            callId: full ? row.callUUID.flatMap(VoicemailSQLiteReader.uuidString) : nil,
            recipient: full ? row.recipient : nil,
            transcriptionStatus: full ? row.transcriptionStatus : nil,
            transcriptType: full ? row.transcriptType : nil,
            transcript: transcript
        )
    }

    /// Line-1 `syncedAt` plus the `>24h ago` warning lead the warnings, matching `CallsService`.
    func page<Item>(
        _ items: [Item], nextCursor: String?, warnings: [String], stoppedEarly: Bool = false
    ) -> SmithPage<PhoneOutcomeExtras, Item> {
        let freshness = SmithSQLiteWALStore.freshness(at: databaseURL)
        let stale = freshness.isStale(threshold: VoicemailSchemaConstants.staleThresholdSeconds, now: now())
        let syncedAt = stale ? freshness.latestModifiedAt : nil
        let staleWarning = syncedAt.map {
            ["Local voicemail store last modified at \($0.ISO8601Format()) (>24h ago); "
                + "macOS updates this database asynchronously."]
        } ?? []
        let all = staleWarning + warnings
        return SmithPage(
            outcome: SmithOutcome(nextCursor: nextCursor, warnings: all.isEmpty ? nil : all),
            extras: PhoneOutcomeExtras(syncedAt: syncedAt, stoppedEarly: stoppedEarly),
            results: items
        )
    }
}
