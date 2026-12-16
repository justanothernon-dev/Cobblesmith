import Foundation
import SmithCore
import SmithSQLite

/// One permitted **Notes Account** row.
struct NotesAccountRecord: Sendable, Equatable {
    let primaryKey: Int64
    let identifier: String
    let name: String
    let type: String
    /// The configured alias, else the account name, else the account identifier.
    let label: String
}

/// The **Notes Accounts** this caller may read. Every query binds these primary keys.
struct NotesAccountScope {
    let accounts: [NotesAccountRecord]
    let resolver: NotesAccountResolver

    var primaryKeys: [Int64] { accounts.map(\.primaryKey) }

    func account(primaryKey: Int64?) -> NotesAccountRecord? {
        accounts.first { $0.primaryKey == primaryKey }
    }

    /// Every available account, or the one an explicit `--account` names by alias, identifier, or account name.
    func selection(_ requested: String?) throws -> [NotesAccountRecord] {
        guard let requested = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty else {
            return accounts
        }
        let identifier = resolver.canonicalIdentifier(requested)
        if let account = accounts.first(where: { $0.identifier.uppercased() == identifier }) { return [account] }
        let named = accounts.filter { $0.name.caseInsensitiveCompare(requested) == .orderedSame }
        guard let account = named.first else { throw NotesErrors.notFound("Notes Account") }
        guard named.count == 1 else { throw NotesErrors.ambiguous }
        return [account]
    }
}

/// Maps configured `notes.accounts` aliases, raw account identifiers, and account names for `--account`.
struct NotesAccountResolver {
    private let identifierByAlias: [String: String]
    private let aliasByIdentifier: [String: String]

    init(config: SmithConfig) {
        let notes = config.domainConfig(NotesConfiguration.self, for: "notes") ?? NotesConfiguration()
        var identifierByAlias: [String: String] = [:]
        var aliasByIdentifier: [String: String] = [:]
        for entry in notes.accounts {
            let alias = Self.trimmed(entry.alias)
            let identifier = Self.trimmed(entry.accountId).uppercased()
            identifierByAlias[alias.lowercased()] = identifier
            if aliasByIdentifier[identifier] == nil { aliasByIdentifier[identifier] = alias }
        }
        self.identifierByAlias = identifierByAlias
        self.aliasByIdentifier = aliasByIdentifier
    }

    /// The uppercased account identifier an alias or raw identifier names.
    func canonicalIdentifier(_ token: String) -> String {
        Self.canonical(token, aliases: identifierByAlias)
    }

    func label(for identifier: String, name: String) -> String {
        aliasByIdentifier[identifier.uppercased()] ?? (Self.trimmed(name).isEmpty ? identifier : name)
    }

    func scope(in snapshot: NotesSQLSnapshot, schema: NotesSchema) throws -> NotesAccountScope {
        let rows = try snapshot.query("""
            SELECT a.Z_PK AS pk, a.ZIDENTIFIER AS identifier, \(schema.sql(.accountName, "a")) AS name,
                   \(schema.sql(.accountType, "a")) AS type
            FROM \(NotesSchema.objectTable) a
            WHERE a.Z_ENT = \(schema.entity("ICAccount")) AND \(schema.live("a"))
            ORDER BY a.Z_PK
            """)
        let accounts: [NotesAccountRecord] = rows.compactMap { row in
            guard let key = row.int64("pk"), let identifier = row.string("identifier") else {
                return nil
            }
            let name = row.string("name") ?? ""
            return NotesAccountRecord(
                primaryKey: key, identifier: identifier, name: name,
                type: Self.typeName(row.int64("type")), label: label(for: identifier, name: name)
            )
        }
        return NotesAccountScope(accounts: accounts, resolver: self)
    }

    private static func typeName(_ raw: Int64?) -> String {
        switch raw {
        case 1: "icloud"
        case 3: "local"
        default: "other"
        }
    }

    private static func canonical(_ token: String, aliases: [String: String]) -> String {
        let value = trimmed(token)
        return aliases[value.lowercased()] ?? value.uppercased()
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
