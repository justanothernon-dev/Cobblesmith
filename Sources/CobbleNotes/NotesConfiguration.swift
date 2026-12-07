import Foundation
import SmithCore

/// Account alias entry inside the `notes` section of `~/.config/cobble/config.json`.
public struct NotesAccountConfigEntry: Codable, Sendable, Equatable {
    public let alias: String
    public let accountId: String

    public init(alias: String, accountId: String) {
        self.alias = alias
        self.accountId = accountId
    }
}

/// Optional `notes` user configuration section mapping friendly aliases to permanent `ICAccount` `ZIDENTIFIER`s.
public struct NotesConfiguration: Codable, Sendable, Equatable {
    public let accounts: [NotesAccountConfigEntry]
    public let defaultAccount: String?

    public init(accounts: [NotesAccountConfigEntry] = [], defaultAccount: String? = nil) {
        self.accounts = accounts
        self.defaultAccount = defaultAccount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try container.decodeIfPresent([NotesAccountConfigEntry].self, forKey: .accounts) ?? []
        defaultAccount = try container.decodeIfPresent(String.self, forKey: .defaultAccount)
    }

    public static func validate(_ rawData: Data, url: URL) throws {
        guard let config = try? JSONDecoder().decode(Self.self, from: rawData) else {
            throw NotesErrors.invalidConfig(
                "notes must hold accounts entries with alias and accountId strings in \(url.path)."
            )
        }
        let aliases = config.accounts.map { normalized($0.alias) }
        let accountIds = config.accounts.map { normalized($0.accountId) }
        guard !aliases.contains(""), !accountIds.contains(""), Set(aliases).count == aliases.count else {
            throw NotesErrors.invalidConfig(
                "notes.accounts requires unique non-blank aliases and non-blank accountId values in \(url.path)."
            )
        }
        if let defaultAccount = config.defaultAccount.map(normalized),
           !aliases.contains(defaultAccount), !accountIds.contains(defaultAccount) {
            throw NotesErrors.invalidConfig(
                "notes.defaultAccount must match a declared alias or accountId in \(url.path)."
            )
        }
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
