// Keychain-keyed index pattern adapted from mp-consulting/apple-mail-mcp (MIT License), modified for Cobblesmith.

import Foundation
import Security
import SmithCore

/// The secret that turns indexed words into opaque tokens. Mail's store sits behind Full Disk Access and
/// the body index does not, so without this key the index file holds no readable Email text.
struct MailBodyIndexKey: Sendable, Equatable {
    /// Loads the key. `true` creates a missing key; `false` returns `nil` instead, keeping searches read-only.
    typealias Provider = @Sendable (_ createIfMissing: Bool) throws -> MailBodyIndexKey?

    static let environmentName = "COBBLE_MAIL_TEST_INDEX_KEY"
    static let service = "dev.cobblesmith.mail.body-index"
    static let account = "token-key"
    static let length = 16

    let bytes: [UInt8]

    init?(bytes: [UInt8]) {
        guard bytes.count == Self.length else { return nil }
        self.bytes = bytes
    }

    /// 32 hex digits. Anything else is `nil`.
    init?(hex: String) {
        let digits = hex.compactMap(\.hexDigitValue)
        guard hex.utf8.count == Self.length * 2, digits.count == hex.count else { return nil }
        bytes = stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) }
    }

    /// The home directory decides, not the environment alone: no variable makes the real user's index use a
    /// key someone else knows. Only an index under another home (a fixture) accepts the fixed test key.
    static func provider(
        home: URL, indexURL: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment,
        realHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Provider {
        let resolvedHome = home.standardizedFileURL.resolvingSymlinksInPath().path
        let resolvedRealHome = realHome.standardizedFileURL.resolvingSymlinksInPath().path
        let target = indexURL ?? home.appendingPathComponent(
            "Library/Application Support/Cobblesmith/mail/body-index.sqlite"
        )
        let resolvedTarget = target.standardizedFileURL.resolvingSymlinksInPath().path
        let realPrefix = resolvedRealHome.hasSuffix("/") ? resolvedRealHome : resolvedRealHome + "/"
        if resolvedHome != resolvedRealHome, !resolvedTarget.hasPrefix(realPrefix),
           let hex = environment[environmentName] {
            if let key = MailBodyIndexKey(hex: hex) { return { _ in key } }
            return { _ in throw MailBodyIndexKeychain.unavailable }
        }
        return MailBodyIndexKeychain.load
    }

    static func fixtureKey(home: URL, environment: [String: String], realHome: URL) -> MailBodyIndexKey? {
        func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        guard resolved(home) != resolved(realHome), let hex = environment[environmentName] else { return nil }
        return MailBodyIndexKey(hex: hex)
    }
}

/// The login Keychain item holding the key. Only index updates and keyword searches read it.
enum MailBodyIndexKeychain {
    static let unavailable = SmithError(
        code: "mail_body_index_key_unavailable", message: "The Mail body index key is unavailable in the Keychain.",
        remediation: "Unlock the login Keychain, then run cobble mail index sync.", retrySafe: true
    )

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: MailBodyIndexKey.service,
         kSecAttrAccount as String: MailBodyIndexKey.account,
         kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }

    static func load(createIfMissing: Bool) throws -> MailBodyIndexKey? {
        if let existing = try read() { return existing }
        guard createIfMissing else { return nil }
        var bytes = [UInt8](repeating: 0, count: MailBodyIndexKey.length)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw unavailable }
        var item = query
        item[kSecAttrLabel as String] = "Cobblesmith Mail body index key"
        item[kSecValueData as String] = Data(bytes)
        let status = SecItemAdd(item as CFDictionary, nil)
        // Another process may have added the key first. Its key wins.
        if status == errSecDuplicateItem, let raced = try read() { return raced }
        guard status == errSecSuccess, let key = MailBodyIndexKey(bytes: bytes) else { throw unavailable }
        return key
    }

    private static func read() throws -> MailBodyIndexKey? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let key = MailBodyIndexKey(bytes: [UInt8](data))
        else { throw unavailable }
        return key
    }
}
