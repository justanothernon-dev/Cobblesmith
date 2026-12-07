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

    public static func validate(_ rawData: Data, url: URL) throws {
        // Red-phase stub.
    }
}
