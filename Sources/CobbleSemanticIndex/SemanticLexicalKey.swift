// Keychain-keyed token pattern adapted from mp-consulting/apple-mail-mcp (MIT License), modified for Cobblesmith.

import CryptoKit
import Foundation
import Security
import SmithCore

/// The secret that turns indexed words into opaque FTS5 tokens, so the Semantic Index holds no readable word.
public struct SemanticLexicalKey: Sendable, Equatable {
    /// Loads the key. `true` creates a missing key; `false` returns `nil` instead, keeping searches read-only.
    public typealias Provider = @Sendable (_ createIfMissing: Bool) throws -> SemanticLexicalKey?

    static let environmentName = "COBBLE_SEARCH_TEST_INDEX_KEY"
    static let service = "dev.cobblesmith.semantic-index"
    static let account = "lexical-key"
    static let length = 32
    static let checkLabel = "cobblesmith-semantic-index-v4"

    private let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.length else { return nil }
        self.bytes = bytes
    }

    /// 64 ASCII hex digits. Anything else is `nil`.
    public init?(hex: String) {
        guard hex.count == Self.length * 2, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let digits = hex.compactMap(\.hexDigitValue)
        guard digits.count == Self.length * 2 else { return nil }
        self.init(bytes: stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0] << 4 | digits[$0 + 1]) })
    }

    /// The home directory and the index path decide, not the environment alone: no variable makes the real
    /// user's index use a key someone else knows. Only a fixture home whose index also sits outside the real
    /// home accepts the fixed test key.
    public static func provider(
        home: URL, indexURL: URL, environment: [String: String] = ProcessInfo.processInfo.environment,
        realHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> Provider {
        fixtureProvider(home: home, indexURL: indexURL, environment: environment, realHome: realHome)
            ?? SemanticLexicalKeychain.load
    }

    /// The fixed test key's provider, or `nil` when the guard sends this index to the login Keychain.
    static func fixtureProvider(
        home: URL, indexURL: URL, environment: [String: String], realHome: URL
    ) -> Provider? {
        func resolved(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        let realPath = resolved(realHome)
        let realPrefix = realPath.hasSuffix("/") ? realPath : realPath + "/"
        let target = resolved(indexURL)
        guard resolved(home) != realPath, target != realPath, !target.hasPrefix(realPrefix),
              let hex = environment[environmentName] else { return nil }
        if let key = SemanticLexicalKey(hex: hex) { return { _ in key } }
        return { _ in throw SemanticLexicalKeychain.unavailable }
    }

    /// Identifies the key an index was built with, without revealing it: `HMAC(key, 0x00 || label)` in hex.
    public var check: String {
        Self.hex(mac([0x00] + Array(Self.checkLabel.utf8)))
    }

    /// Distinct opaque word tokens (`t<16 hex>`) for `text`, in first-seen order. No bigrams or prefixes.
    public func tokens(in text: String) -> [String] {
        var seen: Set<String> = []
        return Self.words(in: text).filter { seen.insert($0).inserted }.map(token)
    }

    func token(_ word: String) -> String {
        "t" + Self.hex(mac([0x01] + Array(word.utf8)).prefix(8))
    }

    /// Words as the index sees them: case, diacritics and width folded, split on anything that is not a
    /// letter or a digit (the Mail body index rules).
    static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private func mac(_ message: [UInt8]) -> [UInt8] {
        Array(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: bytes)))
    }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func lockedError(operation: String) -> SmithError {
        SmithError(
            code: "search_index_key_locked",
            message: "The login Keychain is locked, so the Semantic Index exact-word key cannot be read. \(operation)",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Unlock the login Keychain, then run cobble search index sync.",
            retrySafe: true
        )
    }

    static let mismatchError = SmithError(
        code: "search_index_key_mismatch",
        message: "The Semantic Index was built with a different exact-word key than the one in the Keychain.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Run cobble search index rebuild.",
        retrySafe: false
    )
}

/// The login Keychain item holding the key. Never shows a Keychain prompt.
enum SemanticLexicalKeychain {
    static let unavailable = SmithError(
        code: "search_index_key_unavailable",
        message: "The Semantic Index exact-word key is unavailable in the Keychain.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Unlock the login Keychain, then run cobble search index sync.",
        retrySafe: true
    )

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: SemanticLexicalKey.service,
         kSecAttrAccount as String: SemanticLexicalKey.account,
         kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
    }

    static func load(createIfMissing: Bool) throws -> SemanticLexicalKey? {
        if let existing = try read() { return existing }
        guard createIfMissing else { return nil }
        var bytes = [UInt8](repeating: 0, count: SemanticLexicalKey.length)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw unavailable }
        var item = query
        item[kSecAttrLabel as String] = "Cobblesmith Semantic Index key"
        item[kSecValueData as String] = Data(bytes)
        let status = SecItemAdd(item as CFDictionary, nil)
        // Another process may have added the key first. Its key wins.
        if status == errSecDuplicateItem, let raced = try read() { return raced }
        try throwIfLocked(status)
        guard status == errSecSuccess, let key = SemanticLexicalKey(bytes: bytes) else { throw unavailable }
        return key
    }

    private static func read() throws -> SemanticLexicalKey? {
        var item = query
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try throwIfLocked(status)
        guard status == errSecSuccess, let data = result as? Data,
              let key = SemanticLexicalKey(bytes: [UInt8](data)) else { throw unavailable }
        return key
    }

    private static func throwIfLocked(_ status: OSStatus) throws {
        if status == errSecInteractionNotAllowed {
            throw SemanticLexicalKey.lockedError(operation: "The Semantic Index was left unchanged.")
        }
    }
}
