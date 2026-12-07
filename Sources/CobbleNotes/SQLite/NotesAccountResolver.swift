import Foundation
import SmithCore
import SmithSQLite

/// One permitted **Notes Account** row.
struct NotesAccountRecord: Sendable, Equatable {
    let primaryKey: Int64
    let identifier: String
    let name: String
    let type: String
    /// The configured alias, or the account identifier when none is configured.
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

    /// Every permitted account, or the one an explicit `--account` names.
    func selection(_ requested: String?) throws -> [NotesAccountRecord] {
        guard let requested = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty else {
            return accounts
        }
        let identifier = resolver.canonicalIdentifier(requested)
        guard resolver.permits(identifier) else {
            throw SmithError.scopeDenied("This Scope Token does not grant the requested Notes Account.")
        }
        guard let account = accounts.first(where: { $0.identifier.uppercased() == identifier }) else {
            throw NotesErrors.notFound("Notes Account")
        }
        return [account]
    }
}

/// The single account-scope authority: aliases and raw account identifiers are interchangeable in
/// `notes.accounts`, a Scope Token's account list, and `--account`.
struct NotesAccountResolver {
    private let identifierByAlias: [String: String]
    private let aliasByIdentifier: [String: String]
    /// Uppercased account identifiers the Scope Token lists; `nil` permits every account.
    private let permitted: Set<String>?

    init(config: SmithConfig, rule: ScopeDomainRule?) {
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
        if let listed = rule?.accounts, !listed.isEmpty {
            permitted = Set(listed.map { Self.canonical($0, aliases: identifierByAlias) })
        } else {
            permitted = nil
        }
    }

    /// The uppercased account identifier an alias or raw identifier names.
    func canonicalIdentifier(_ token: String) -> String {
        Self.canonical(token, aliases: identifierByAlias)
    }

    func permits(_ identifier: String) -> Bool {
        permitted?.contains(identifier.uppercased()) ?? true
    }

    func label(for identifier: String) -> String {
        aliasByIdentifier[identifier.uppercased()] ?? identifier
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
            guard let key = row.int64("pk"), let identifier = row.string("identifier"), permits(identifier) else {
                return nil
            }
            return NotesAccountRecord(
                primaryKey: key, identifier: identifier, name: row.string("name") ?? "",
                type: Self.typeName(row.int64("type")), label: label(for: identifier)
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
