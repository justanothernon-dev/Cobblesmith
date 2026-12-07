import SmithTestSupport
@testable import CobbleMail
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Mail read limit after body phrase verification")
struct MailReadLimitVerificationTests {
    private static let accountID = "33333333-3333-4333-8333-333333333333"

    @Test("--limit counts verified phrase matches, so newer bigram-only hits cannot hide an older exact match")
    func limitAppliesToVerifiedMatches() throws {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-read-limit")
        defer { fixture.cleanup() }
        try fixture.addAccount(id: Self.accountID, name: "Work", username: "sam.work@example.org")
        let inbox = try fixture.addMailbox(accountID: Self.accountID, path: "INBOX")
        func add(_ rowID: Int64, _ body: String) throws {
            try fixture.addEmail(SyntheticEmailSpec(
                rowID: rowID, subject: "Note \(rowID)", senderAddress: "ops@vendor.example", toAddresses: [],
                dateReceived: Date(timeIntervalSince1970: 1_782_000_000 + Double(rowID)), mailboxID: inbox,
                conversationID: rowID, internetMessageID: "note-\(rowID)@example.org", plainBody: body
            ))
        }
        try add(700, "An older note with alpha beta gamma in order.")
        try add(701, "A second older alpha beta gamma mention.")
        // Newer Emails hold both bigrams of the phrase but never the contiguous phrase.
        for rowID in Int64(710)..<Int64(770) { try add(rowID, "alpha beta then beta gamma, apart.") }

        let accounts = ["accounts": ["work": ["accountId": Self.accountID]]]
        let config = SmithConfig(domainConfigs: ["mail": try JSONSerialization.data(withJSONObject: accounts)])
        let index = MailIndex(version: "V10", url: fixture.indexURL)
        let bodyIndex = MailBodyIndex(url: fixture.homeURL.appendingPathComponent("index/body-index.sqlite")) { _ in
            MailBodyIndexKey(hex: "00112233445566778899aabbccddeeff")
        }
        var service = MailBodyIndexService(config: config, rule: nil)
        service.bodyIndex = bodyIndex
        service.locate = { index }
        _ = try service.run(.sync)

        var reader = MailReader(config: config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.bodyIndex = bodyIndex
        reader.locate = { index }
        func read(limit: Int) throws -> [MailEmailItem] {
            let operation = MailOperation.read(#""alpha beta gamma""#, limit: limit, wrap: false)
            guard case let .emails(emails) = try reader.read(operation, account: "work", allAccounts: false)
            else { return [] }
            return emails.results
        }

        let one = try read(limit: 1)
        #expect(one.map(\.emailId) == ["V10:701"])
        #expect(one.first?.body?.contains("alpha beta gamma") == true)
        #expect(try read(limit: 5).map(\.emailId) == ["V10:701", "V10:700"])

        guard case let .emails(batchRead) = try reader.read(
            .readIDs(["V10:700", "V10:715"], wrap: false), account: "work", allAccounts: false
        ) else {
            Issue.record("Expected email batch from readIDs")
            return
        }
        #expect(Set(batchRead.results.map(\.emailId)) == Set(["V10:700", "V10:715"]))
        #expect(batchRead.results.allSatisfy { ($0.body ?? "").isEmpty == false })
    }
}
