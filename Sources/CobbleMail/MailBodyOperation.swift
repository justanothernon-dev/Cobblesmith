import SmithCore
import SmithSQLite

public struct MailAttachmentRequest: Equatable, Sendable {
    let emailID: String
    let output: String
    let name: String?
    let part: String?

    public init(emailID: String, output: String, name: String?, part: String?) {
        self.emailID = emailID
        self.output = output
        self.name = name
        self.part = part
    }
}

extension MailOperation {
    var searchArguments: [String]? {
        switch self {
        case let .search(args, _), let .read(args, _, _): args
        default: nil
        }
    }

    var requiresDraft: Bool {
        switch self {
        case .drafts, .draft: true
        default: false
        }
    }

    var wrapsBody: Bool {
        switch self {
        case let .get(_, wrap), let .read(_, _, wrap), let .readIDs(_, wrap), let .thread(_, wrap), let .draft(_, wrap):
            wrap
        default: false
        }
    }

    var requiresSingleEmail: Bool {
        switch self {
        case .get, .draft, .saveAttachment: true
        default: false
        }
    }

    var oldestFirst: Bool {
        if case .thread = self { return true }
        return false
    }

    func applyTarget(to predicate: inout MailPredicate, version: String) throws -> Int? {
        switch self {
        case let .get(id, _), let .draft(id, _): return try Self.target(id, version: version, predicate: &predicate)
        case let .saveAttachment(request):
            return try Self.target(request.emailID, version: version, predicate: &predicate)
        case let .search(_, limit), let .threads(limit): return try limit.map(Self.validatedLimit)
        case let .read(_, limit, _): return try Self.validatedLimit(limit)
        case let .readIDs(ids, _): return try Self.targetIDs(ids, version: version, predicate: &predicate)
        case let .thread(id, _):
            if id.hasPrefix("email:"), let rowID = Int64(id.dropFirst("email:".count)) {
                predicate.constrain("m.conversation_id = 0 AND m.rowid = ?", .integer(rowID))
            } else if let conversation = Int64(id), conversation != 0 {
                predicate.constrain("m.conversation_id = ?", .integer(conversation))
            } else {
                throw Self.invalidTarget("Pass an Email Thread ID from mail threads.")
            }
            return nil
        default: return nil
        }
    }

    private static func validatedLimit(_ limit: Int) throws -> Int {
        guard limit > 0 else { throw invalidTarget("Pass a positive --limit.") }
        return limit
    }

    private static func target(_ id: String, version: String, predicate: inout MailPredicate) throws -> Int {
        let pieces = id.split(separator: ":", omittingEmptySubsequences: false)
        if pieces.count == 2, pieces[0].first == "V", Int(pieces[0].dropFirst()) != nil,
           let rowID = Int64(pieces[1]) {
            guard pieces[0] == version, rowID > 0 else { throw invalidTarget("Pass an Email ID for this Mail store.") }
            predicate.constrain("m.rowid = ?", .integer(rowID))
        } else if let rowID = Int64(id), rowID > 0 {
            predicate.constrain("m.rowid = ?", .integer(rowID))
        } else {
            let messageID = MailMessageContent.normalizedMessageID(id)
            guard !messageID.isEmpty else { throw invalidTarget("Pass an Email ID or a Message-ID.") }
            predicate.constrain("g.message_id_header IN (?, ?)", .text(messageID), .text("<\(messageID)>"))
        }
        // A Message-ID can name multiple local copies, including copies in separate accounts.
        return 2
    }

    private static func targetIDs(_ ids: [String], version: String, predicate: inout MailPredicate) throws -> Int {
        guard !ids.isEmpty else { throw invalidTarget("Pass at least one Email ID to --ids.") }
        let rowIDs: [Int64] = try ids.map { id in
            let pieces = id.split(separator: ":", omittingEmptySubsequences: false)
            if pieces.count == 2, pieces[0].first == "V", Int(pieces[0].dropFirst()) != nil,
               let rowID = Int64(pieces[1]) {
                guard pieces[0] == version, rowID > 0 else {
                    throw invalidTarget("Pass an Email ID for this Mail store.")
                }
                return rowID
            }
            if let rowID = Int64(id), rowID > 0 { return rowID }
            throw invalidTarget("Pass numeric or \(version):<rowID> Email IDs to --ids.")
        }
        let placeholders = Array(repeating: "?", count: rowIDs.count).joined(separator: ", ")
        predicate.constrainValues("m.rowid IN (\(placeholders))", rowIDs.map(SmithSQLiteValue.integer))
        return rowIDs.count
    }

    private static func invalidTarget(_ message: String) -> SmithError {
        SmithError(code: "invalid_mail_target", message: message, exitCode: .usageError)
    }
}
