import SmithTestSupport
@testable import CobbleMail
import Darwin
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Mail Body Index")
struct MailBodyIndexTests {
    private static let keyHex = "00112233445566778899aabbccddeeff"

    @Test("SipHash-2-4 matches the reference vectors")
    func sipHashReferenceVectors() {
        let hasher = MailSipHash(key: Array(0..<16))
        #expect(hasher.hash([UInt8]()) == 0x726f_db47_dd0e_0e31)
        #expect(hasher.hash(Array(UInt8(0)..<15)) == 0xa129_ca61_49be_45e5)
        #expect(hasher.hash(Array(UInt8(0)..<8)) == 0x93f5_f579_9a93_2462)
    }

    @Test("Words fold case, diacritics and width, and each token kind hashes in its own domain")
    func tokenizationAndHashDomains() throws {
        #expect(MailBodyTokens.words(in: "Café-Ｏrbital, TELEMETRY_2 notes!")
            == ["cafe", "orbital", "telemetry", "2", "notes"])
        let tokens = MailBodyTokens(key: try #require(MailBodyIndexKey(hex: Self.keyHex)))
        let hashes: Set<UInt64> = [tokens.word("orbital"), tokens.prefix("orbital"), tokens.bigram("orbital", "x"),
                                   tokens.word("orbital x"), UInt64(bitPattern: tokens.check)]
        #expect(hashes.count == 5)
        #expect(MailBodyTokens.text(0xab).count == 16)

        let document = tokens.document(rowID: 1, text: "Orbital telemetry, orbital notes")
        #expect(Set(document.words.keys) == ["orbital", "telemetry", "notes"])
        #expect(document.bigrams == [tokens.bigram("orbital", "telemetry"), tokens.bigram("telemetry", "orbital"),
                                     tokens.bigram("orbital", "notes")])
    }

    @Test("Prefixes cover three to twenty characters and terms choose prefix, word or phrase")
    func prefixExpansionAndTerms() throws {
        let tokens = MailBodyTokens(key: try #require(MailBodyIndexKey(hex: Self.keyHex)))
        #expect(tokens.prefixes(of: "ab").isEmpty)
        #expect(tokens.prefixes(of: "orbital") == ["orb", "orbi", "orbit", "orbita", "orbital"].map(tokens.prefix))
        #expect(tokens.prefixes(of: String(repeating: "a", count: 30)).count == 18)

        #expect(MailBodyTokens.term("Orbital", quoted: false) == .prefix("orbital"))
        #expect(MailBodyTokens.term("Orbital", quoted: true) == .word("orbital"))
        #expect(MailBodyTokens.term("ok", quoted: false) == .word("ok"))
        #expect(MailBodyTokens.term("orbital telemetry", quoted: true) == .phrase(["orbital", "telemetry"]))
        #expect(MailBodyTokens.term("ops@vendor.example", quoted: false) == .phrase(["ops", "vendor", "example"]))
        #expect(MailBodyTokens.term("!!", quoted: false) == nil)
    }

    @Test("Search queries split bare keywords and quoted phrases from metadata operators")
    func searchQueryBodyTerms() throws {
        let query = try MailSearchQuery(#"is:unread quantumledger "orbital telemetry" from:Example Team "late note""#)
        #expect(query.filters == [.read(false), .from("Example Team")])
        #expect(query.terms == [.prefix("quantumledger"), .phrase(["orbital", "telemetry"]),
                                .phrase(["late", "note"])])
        #expect(try MailSearchQuery(#""is:unread""#).terms == [.phrase(["is", "unread"])])
        #expect(throws: SmithError.self) { try MailSearchQuery("category:promotions quantumledger") }
        #expect(throws: SmithError.self) { try MailSearchQuery("!!") }
    }

    @Test("The fixed test key applies only to an index outside the real home directory")
    func fixtureKeyNeedsAnotherHome() throws {
        let real = URL(fileURLWithPath: "/var/cbl-real-home", isDirectory: true)
        let fixture = URL(fileURLWithPath: "/tmp/cbl-fixture-home", isDirectory: true)
        let environment = [MailBodyIndexKey.environmentName: Self.keyHex]
        #expect(MailBodyIndexKey.fixtureKey(home: real, environment: environment, realHome: real) == nil)
        #expect(MailBodyIndexKey.fixtureKey(home: fixture, environment: [:], realHome: real) == nil)
        #expect(MailBodyIndexKey.fixtureKey(home: fixture, environment: [MailBodyIndexKey.environmentName: "xyz"],
                                            realHome: real) == nil)
        let key = try #require(MailBodyIndexKey.fixtureKey(home: fixture, environment: environment, realHome: real))
        #expect(key.bytes == [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
                              0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff])
    }

    @Test("Keyword prefixes, exact words and phrases match through hashes alone")
    func prefixWordAndPhraseMatching() throws {
        try withIndex { index, _ in
            try index.update(storeVersion: "V10") { writer in
                _ = try writer.watermarks(["acct"])
                try writer.write(MailBodyIndexBatch(documents: [
                    writer.tokens.document(rowID: 1, accountID: "acct",
                                           text: "Review quantumledger metrics and orbital telemetry notes"),
                    writer.tokens.document(rowID: 2, accountID: "acct", text: "Telemetry from the orbital quantum lab")
                ], watermarks: ["acct": 2]))
            }
            func find(_ terms: MailBodyTerm...) throws -> [Int64] {
                try index.candidates(terms, storeVersion: "V10", accountIDs: ["ACCT"])
            }
            #expect(try find(.prefix("quantum")) == [1, 2])
            #expect(try find(.prefix("quantumledger")) == [1])
            #expect(try find(.word("quantum")) == [2])
            #expect(try find(.phrase(["orbital", "telemetry"])) == [1])
            #expect(try find(.phrase(["orbital", "telemetry", "notes"])) == [1])
            #expect(try find(.prefix("tele"), .prefix("lab")) == [2])
            #expect(try find(.prefix("absent")).isEmpty)
        }
    }

    @Test("Index files are owner-only, excluded from backups and hold no readable Email text")
    func protectedZeroPlaintextFiles() throws {
        try withIndex { index, _ in
            let canaries = ["quantumledger", "orbital", "telemetry", "velvetlantern"]
            func assertProtected() throws {
                for suffix in ["", "-wal", "-shm"] {
                    let path = index.url.path + suffix
                    guard FileManager.default.fileExists(atPath: path) else { continue }
                    var info = stat()
                    #expect(lstat(path, &info) == 0)
                    #expect(info.st_mode & 0o777 == 0o600)
                    let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
                    let text = String(bytes: bytes, encoding: .isoLatin1)?.lowercased() ?? ""
                    for canary in canaries { #expect(!text.contains(canary), "\(canary) is readable in \(suffix)") }
                }
            }
            try index.update(storeVersion: "V10") { writer in
                let text = "Review QuantumLedger metrics, orbital telemetry and the velvetlantern cafe"
                try writer.write(MailBodyIndexBatch(documents: [writer.tokens.document(rowID: 7, text: text)]))
                // The write-ahead log exists only while the writer holds the index open.
                #expect(FileManager.default.fileExists(atPath: index.url.path + "-wal"))
                try assertProtected()
            }
            try assertProtected()
            var directory = stat()
            #expect(lstat(index.url.deletingLastPathComponent().path, &directory) == 0)
            #expect(directory.st_mode & 0o777 == 0o700)
            #expect(try index.url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }

    @Test("A rotated or missing key, or a new Mail store version, rebuilds the index from empty")
    func keyRotationAndStoreVersionRebuild() throws {
        try withIndex { index, url in
            func fill(_ index: MailBodyIndex, storeVersion: String) throws {
                try index.update(storeVersion: storeVersion) { writer in
                    try writer.write(MailBodyIndexBatch(
                        documents: [writer.tokens.document(rowID: 5, accountID: "acct", text: "orbital telemetry")],
                        missing: [6: "acct"], watermarks: ["acct": 6]
                    ))
                }
            }
            try fill(index, storeVersion: "V10")
            #expect(index.status() == MailBodyIndexStatus(present: true, storeVersion: "V10", watermarkRowId: 6,
                                                         pendingCount: 1))
            #expect(try index.candidates([.word("orbital")], storeVersion: "V10", accountIDs: ["acct"]) == [5])

            // The same key and store version keep the index.
            try index.update(storeVersion: "V10") { _ in }
            #expect(index.status().watermarkRowId == 6)

            // Mail migrated its store: row IDs mean something else now.
            #expect(throws: SmithError.self) {
                try index.candidates([.word("orbital")], storeVersion: "V11", accountIDs: ["acct"])
            }
            try index.update(storeVersion: "V11") { _ in }
            #expect(index.status() == MailBodyIndexStatus(present: true, storeVersion: "V11", watermarkRowId: 0,
                                                         pendingCount: 0))

            // A rotated key cannot read the old hashes, and a search never rebuilds.
            try fill(index, storeVersion: "V11")
            let rotated = try #require(MailBodyIndexKey(hex: "ffeeddccbbaa99887766554433221100"))
            let other = MailBodyIndex(url: url) { _ in rotated }
            #expect(throws: SmithError.self) {
                try other.candidates([.word("orbital")], storeVersion: "V11", accountIDs: ["acct"])
            }
            #expect(other.status().watermarkRowId == 6)
            try other.update(storeVersion: "V11") { _ in }
            #expect(other.status().watermarkRowId == 0)

            // A search with no key in the Keychain fails instead of creating one.
            let keyless = MailBodyIndex(url: url) { _ in nil }
            #expect(throws: SmithError.self) {
                try keyless.candidates([.word("orbital")], storeVersion: "V11", accountIDs: [])
            }
        }
    }

    @Test("Status is absent without a file and never asks for the key")
    func passiveStatus() throws {
        try withIndex { _, url in
            let passive = MailBodyIndex(url: url) { _ in
                Issue.record("Status must not load the key")
                return nil
            }
            #expect(passive.status() == .absent)
            try MailBodyIndex(url: url, key: Self.key).update(storeVersion: "V10") { _ in }
            #expect(passive.status().present)
        }
    }

    @Test("Sync indexes only granted Mail Accounts, retries pending bodies and search stays inside the grant")
    func scopedSyncPendingRetryAndCrossAccountIsolation() throws {
        let store = try ScopedStore()
        defer { store.fixture.cleanup() }
        let workRule = ScopeDomainRule(level: "r", accounts: ["work"])

        // A work-only sync indexes work Emails and leaves the personal account unindexed.
        #expect(try store.service(workRule).run(.sync).status == MailBodyIndexStatus(
            present: true, storeVersion: "V10", watermarkRowId: 903, pendingCount: 1))
        #expect(try store.search("quantumledger", account: "work", rule: workRule) == ["V10:901"])
        #expect(try store.candidates("velvetlantern").isEmpty)
        #expect(throws: SmithError.self) { try store.search("velvetlantern", account: "personal", rule: nil) }

        // The owner's sync adds the personal account. Work-scoped candidates stay empty inside SQLite,
        // while personal-scoped candidates return the personal Email.
        #expect(try store.service(nil).run(.sync).status.pendingCount == 1)
        #expect(try store.candidates("velvetlantern").isEmpty)
        #expect(try store.candidates("velvetlantern", accountID: ScopedStore.personalID) == [902])
        #expect(try store.search("velvetlantern", account: "work", rule: workRule).isEmpty)
        #expect(try store.search("velvetlantern", account: "personal", rule: nil) == ["V10:902"])
        #expect(try store.search(#""orbital telemetry""#, account: "work", rule: workRule) == ["V10:901"])
        #expect(try store.search(#""telemetry orbital""#, account: "work", rule: workRule).isEmpty)
        #expect(try store.search("is:read quantumledger", account: "work", rule: workRule).isEmpty)

        // Mail downloads the pending body: the next sync indexes it and clears the retry.
        try store.writeLateBody(rowID: 903, body: "Late solarbeacon.")
        #expect(try store.service(workRule).run(.sync).status.pendingCount == 0)
        #expect(try store.search("solarbeacon", account: "work", rule: workRule) == ["V10:903"])

        // A rebuild starts from empty and covers the caller's accounts again.
        #expect(try store.service(nil).run(.rebuild).status == MailBodyIndexStatus(
            present: true, storeVersion: "V10", watermarkRowId: 903, pendingCount: 0))
        #expect(try store.search("solarbeacon", account: "work", rule: workRule) == ["V10:903"])
    }
}

/// A two-account Mail store with one Email whose body is not on disk yet, and an index beside it.
private struct ScopedStore {
    static let personalID = "11111111-1111-4111-8111-111111111111"
    static let workID = "22222222-2222-4222-8222-222222222222"

    let fixture: MailV10FixtureBuilder
    let config: SmithConfig
    let index: MailIndex
    let bodyIndex: MailBodyIndex

    init() throws {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-idx-unit")
        self.fixture = fixture
        try fixture.addAccount(id: Self.personalID, name: "Personal", username: "alex.home@example.com")
        try fixture.addAccount(id: Self.workID, name: "Work", username: "alex.work@example.org")
        let personal = try fixture.addMailbox(accountID: Self.personalID, path: "INBOX")
        let work = try fixture.addMailbox(accountID: Self.workID, path: "INBOX")
        func add(_ rowID: Int64, _ mailbox: Int64, _ body: String, written: Bool = true) throws {
            try fixture.addEmail(SyntheticEmailSpec(
                rowID: rowID, subject: "Note \(rowID)", senderAddress: "ops@vendor.example", toAddresses: [],
                dateReceived: Date(timeIntervalSince1970: 1_782_000_000 + Double(rowID)), mailboxID: mailbox,
                conversationID: rowID, internetMessageID: "note-\(rowID)@example.org", plainBody: body,
                writeEmlxFile: written
            ))
        }
        try add(901, work, "Review quantumledger metrics and orbital telemetry notes.")
        try add(902, personal, "Meet near velvetlantern cafe at seven.")
        try add(903, work, "Not written yet", written: false)
        let accounts = ["accounts": ["personal": ["accountId": Self.personalID], "work": ["accountId": Self.workID]]]
        config = SmithConfig(domainConfigs: ["mail": try JSONSerialization.data(withJSONObject: accounts)])
        index = MailIndex(version: "V10", url: fixture.indexURL)
        bodyIndex = MailBodyIndex(url: fixture.homeURL.appendingPathComponent("index/body-index.sqlite")) { _ in
            MailBodyIndexKey(hex: "00112233445566778899aabbccddeeff")
        }
    }

    func service(_ rule: ScopeDomainRule?) -> MailBodyIndexService {
        var service = MailBodyIndexService(config: config, rule: rule)
        service.bodyIndex = bodyIndex
        service.locate = { index }
        return service
    }

    func search(_ text: String, account: String, rule: ScopeDomainRule?) throws -> [String] {
        var reader = MailReader(config: config, rule: rule,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.bodyIndex = bodyIndex
        reader.locate = { index }
        guard case let .emails(_, emails) = try reader.read(.search(text), account: account, allAccounts: false)
        else { return ["unexpected result"] }
        return emails.map(\.emailId)
    }

    /// What the index alone returns for a keyword inside the given Mail Account.
    func candidates(_ keyword: String, accountID: String = Self.workID) throws -> [Int64] {
        try bodyIndex.candidates([.prefix(keyword)], storeVersion: "V10",
                                 storeIdentity: try index.storeIdentity(), accountIDs: [accountID])
    }

    func writeLateBody(rowID: Int64, body: String) throws {
        let messages = fixture.mailboxDataDirectory(accountID: Self.workID, path: "INBOX")
            .appendingPathComponent("Messages", isDirectory: true)
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        let headers = "Message-ID: <note-\(rowID)@example.org>\r\nContent-Type: text/plain\r\n\r\n"
        let mime = Data((headers + body + "\r\n").utf8)
        try (Data("\(mime.count)\n".utf8) + mime + Data(MailFixtureSQL.emlxPlist.utf8))
            .write(to: messages.appendingPathComponent("\(rowID).emlx"))
    }
}

private extension MailBodyIndexTests {
    static let key: MailBodyIndexKey.Provider = { _ in MailBodyIndexKey(hex: keyHex) }

    func withIndex(_ body: (MailBodyIndex, URL) throws -> Void) throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-body-index-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("mail/body-index.sqlite")
        try body(MailBodyIndex(url: url, key: Self.key), url)
    }
}
