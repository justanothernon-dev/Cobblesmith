import Foundation
import SmithCore
import SmithIdentity
import SmithSQLite

/// Query filter options for `CallsService.list(_:)`.
public struct CallsListFilter: Sendable, Equatable {
    public let direction: CallDirection?
    public let service: CallServiceKind?
    public let media: CallMediaKind?
    public let contact: String?
    public let since: Date?
    public let before: Date?
    public let unreadOnly: Bool
    public let limit: Int
    public let cursor: PhoneCursor?

    public init(
        direction: CallDirection? = nil,
        service: CallServiceKind? = nil,
        media: CallMediaKind? = nil,
        contact: String? = nil,
        since: Date? = nil,
        before: Date? = nil,
        unreadOnly: Bool = false,
        limit: Int = CallsSchemaConstants.defaultLimit,
        cursor: PhoneCursor? = nil
    ) {
        self.direction = direction
        self.service = service
        self.media = media
        self.contact = contact
        self.since = since
        self.before = before
        self.unreadOnly = unreadOnly
        self.limit = limit
        self.cursor = cursor
    }
}

/// Passive read-only macOS Call History service over `CallHistory.storedata`.
public struct CallsService: Sendable {
    public let storeURL: URL
    public let environment: any SystemEnvironment
    public let executionMode: DoctorExecutionMode
    public let contactResolver: ContactResolver
    public let now: @Sendable () -> Date

    public init(
        storeURL: URL = CallsStorePaths.defaultDatabaseURL(),
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        executionMode: DoctorExecutionMode = .permissionHost,
        contactResolver: ContactResolver = ContactResolver(),
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.storeURL = storeURL
        self.environment = environment
        self.executionMode = executionMode
        self.contactResolver = contactResolver
        self.now = now
    }

    public func list(
        _ filter: CallsListFilter = CallsListFilter()
    ) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem> {
        guard (1...CallsSchemaConstants.maxLimit).contains(filter.limit) else {
            throw PhoneErrors.usageError("--limit must be between 1 and \(CallsSchemaConstants.maxLimit).")
        }
        let trimmedContact = try filter.contact.map { raw -> String in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PhoneErrors.usageError("--contact must not be empty.")
            }
            return trimmed
        }
        let access = environment.fullDiskAccessState(executionMode: executionMode)
        guard access == .granted else {
            throw PhoneErrors.fullDiskAccessRequired(domain: "Call History", status: access)
        }
        let contactMatch = try trimmedContact.map {
            try ContactQueryMatcher(resolver: contactResolver).match($0, channel: .phoneOrEmail)
        }
        let ((pageRows, handles), hasMore) = try read { reader in
            let query = try Self.query(for: filter, contact: contactMatch, reader: reader)
            let rows = try reader.rows(query, limit: filter.limit + 1)
            let slice = Array(rows.prefix(filter.limit))
            return ((slice, try reader.participants(for: slice.map(\.rowPK))), rows.count > filter.limit)
        }
        let last = hasMore ? pageRows.last : nil
        let cursor = last.map { PhoneCursor(rawTimestamp: $0.rawDate, rowPK: $0.rowPK).encode() }
        return page(rows: pageRows, handles: handles, includeDetails: false, nextCursor: cursor)
    }

    public func get(
        id: String
    ) throws -> SmithPage<PhoneOutcomeExtras, CallRecordItem> {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PhoneErrors.callNotFound(trimmed) }
        let (rows, handles) = try read { reader -> ([CallsRawRow], [Int64: [CallsRawHandle]]) in
            let trim = "TRIM(c.ZUNIQUE_ID, char(9, 10, 11, 12, 13, 32))"
            var rows = try reader.rows(CallsQuery(clauses: ["c.ZUNIQUE_ID = ?"], bindings: [.text(trimmed)]), limit: 1)
            if rows.isEmpty, trimmed.hasPrefix("pk-"), let rowPK = Int64(trimmed.dropFirst(3)) {
                rows = try reader.rows(
                    CallsQuery(clauses: ["c.Z_PK = ? AND (c.ZUNIQUE_ID IS NULL OR \(trim) = '')"],
                               bindings: [.integer(rowPK)]),
                    limit: 1
                )
            }
            if rows.isEmpty, UUID(uuidString: trimmed) == nil {
                rows = try reader.rows(CallsQuery(clauses: ["\(trim) = ?"], bindings: [.text(trimmed)]), limit: 1)
            }
            if rows.isEmpty {
                // `rows` orders newest first, so several case-folded matches resolve deterministically.
                rows = try reader.rows(
                    CallsQuery(clauses: ["UPPER(\(trim)) = UPPER(?)"], bindings: [.text(trimmed)]), limit: 1
                )
            }
            return (rows, try reader.participants(for: rows.map(\.rowPK)))
        }
        guard !rows.isEmpty else { throw PhoneErrors.callNotFound(trimmed) }
        return page(rows: rows, handles: handles, includeDetails: true, nextCursor: nil)
    }

    private func read<T>(_ body: (CallsSQLiteReader) throws -> T) throws -> T {
        try SmithSQLiteWALStore.shared(for: storeURL).read(
            at: storeURL, environment: environment, executionMode: executionMode,
            errors: PhoneErrors.callsWALStoreErrors
        ) { database in
            try body(CallsSQLiteReader(database: database, schema: try CallsSchemaResolver.resolve(database)))
        }
    }
}

extension CallsService {
    static func query(
        for filter: CallsListFilter, contact: ContactQueryMatch?, reader: CallsSQLiteReader
    ) throws -> CallsQuery {
        var query = CallsQuery()
        addDirection(filter.direction, to: &query)
        addService(filter.service, to: &query)
        try addMedia(filter.media, schema: reader.schema, to: &query)
        if filter.unreadOnly {
            guard reader.schema.has("ZREAD") else {
                throw PhoneErrors.unsupportedFilter("--unread needs ZREAD, which this Call History store lacks.")
            }
            query.add("c.ZREAD = 0")
        }
        PhoneSQLHelpers.appendDateAndCursorClauses(
            dateColumn: "c.ZDATE", since: filter.since, before: filter.before, cursor: filter.cursor,
            clauses: &query.clauses, bindings: &query.bindings
        )
        if let contact {
            let (clause, bindings) = reader.contactClause(
                keys: contact.handleKeys,
                // A matched Contact Card filters by its Handles alone; caller-ID text is for unresolved queries.
                fallback: contact.matchedContactCard ? nil : contact.fallbackNameOrHandleQuery
            )
            query.add(clause, bindings)
        }
        return query
    }

    private static func addDirection(_ direction: CallDirection?, to query: inout CallsQuery) {
        let originated = "COALESCE(c.ZORIGINATED, 0)"
        let answered = "COALESCE(c.ZANSWERED, 0)"
        switch direction {
        case .outgoing: query.add("\(originated) != 0")
        case .incoming: query.add("\(originated) = 0 AND \(answered) != 0")
        case .missed: query.add("\(originated) = 0 AND \(answered) = 0")
        case nil: break
        }
    }

    private static func addService(_ service: CallServiceKind?, to query: inout CallsQuery) {
        let known: [SmithSQLiteValue] = [.text(CallsSchemaConstants.telephonyProvider),
                                         .text(CallsSchemaConstants.faceTimeProvider)]
        switch service {
        case .telephony: query.add("c.ZSERVICE_PROVIDER = ?", [known[0]])
        case .facetime: query.add("c.ZSERVICE_PROVIDER = ?", [known[1]])
        case .other: query.add("(c.ZSERVICE_PROVIDER IS NULL OR c.ZSERVICE_PROVIDER NOT IN (?, ?))", known)
        case nil: break
        }
    }

    private static func addMedia(_ media: CallMediaKind?, schema: CallsSchema, to query: inout CallsQuery) throws {
        guard let media else { return }
        guard schema.has("ZCALLTYPE") else {
            throw PhoneErrors.unsupportedFilter("--media needs ZCALLTYPE, which this Call History store lacks.")
        }
        let audio = CallsSchemaConstants.audioCallTypes.map(String.init).joined(separator: ", ")
        let video = CallsSchemaConstants.videoCallTypes.map(String.init).joined(separator: ", ")
        switch media {
        case .audio: query.add("c.ZCALLTYPE IN (\(audio))")
        case .video: query.add("c.ZCALLTYPE IN (\(video))")
        case .unknown: query.add("(c.ZCALLTYPE IS NULL OR c.ZCALLTYPE NOT IN (\(audio), \(video)))")
        }
    }

    func page(
        rows: [CallsRawRow], handles: [Int64: [CallsRawHandle]], includeDetails: Bool, nextCursor: String?
    ) -> SmithPage<PhoneOutcomeExtras, CallRecordItem> {
        let participantsByRow = rows.map { row in
            handles[row.rowPK] ?? row.address.flatMap { address in
                let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : [CallsRawHandle(value: trimmed, normalized: nil)]
            } ?? []
        }
        let distinct = Array(Set(participantsByRow.flatMap { $0.map(\.value) })).sorted()
        // Passive: denied or undetermined Contacts degrade to raw Handles without prompting.
        let resolutions = (try? contactResolver.resolveHandles(distinct)) ?? []
        var names: [String: String] = [:]
        var normalized: [String: String] = [:]
        for resolution in resolutions {
            names[resolution.rawHandle] = resolution.contact?.displayName
            normalized[resolution.rawHandle] = resolution.normalizedHandle
        }
        let items = zip(rows, participantsByRow).map { row, raw in
            let participants = raw.map { handle in
                let cleanHandle = Self.nonEmpty(normalized[handle.value])
                    ?? Self.nonEmpty(handle.normalized)
                    ?? handle.value
                return PhoneParticipant(
                    handle: cleanHandle,
                    displayName: names[handle.value] ?? (raw.count == 1 ? Self.nonEmpty(row.name) : nil)
                )
            }
            return item(row, participants: participants, includeDetails: includeDetails)
        }
        let storeModifiedAt = PhoneStoreDiagnostics.staleModifiedAt(of: storeURL, now: now())
        let warnings = storeModifiedAt.map { [PhoneStoreDiagnostics.staleWarning(store: "calls", modifiedAt: $0)] }
        return SmithPage(
            outcome: SmithOutcome(nextCursor: nextCursor, warnings: warnings),
            extras: PhoneOutcomeExtras(storeModifiedAt: storeModifiedAt),
            results: items
        )
    }

    private func item(_ row: CallsRawRow, participants: [PhoneParticipant], includeDetails: Bool) -> CallRecordItem {
        let service = CallsSchemaConstants.service(forProvider: row.serviceProvider)
        return CallRecordItem(
            id: row.canonicalID,
            date: Date(timeIntervalSinceReferenceDate: row.rawDate),
            durationSeconds: row.duration,
            direction: CallsSchemaConstants.direction(originated: row.originated, answered: row.answered),
            service: service,
            media: CallsSchemaConstants.media(forCallType: row.callType),
            participants: participants,
            unread: row.read.map { $0 == 0 },
            hasVoicemail: row.hasMessage.map { $0 != 0 },
            serviceProvider: service == .other ? Self.nonEmpty(row.serviceProvider) : nil,
            isoCountryCode: includeDetails ? Self.nonEmpty(row.isoCountryCode) : nil,
            location: includeDetails ? Self.nonEmpty(row.location) : nil,
            originatingDevice: includeDetails ? Self.nonEmpty(row.originatingDevice) : nil,
            junkConfidence: row.junkConfidence,
            blockedByExtension: includeDetails ? Self.nonEmpty(row.blockedByExtension) : nil,
            disconnectedCause: includeDetails ? row.disconnectedCause : nil
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
