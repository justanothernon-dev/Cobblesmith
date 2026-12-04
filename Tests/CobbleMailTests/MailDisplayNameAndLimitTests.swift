import SmithTestSupport
@testable import CobbleMail
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Mail participant display-name matching and search --limit")
struct MailDisplayNameAndLimitTests {
    private static let accountID = "44444444-4444-4444-8444-444444444444"

    private struct FixtureBundle {
        let fixture: MailV10FixtureBuilder
        let config: SmithConfig
        let index: MailIndex
    }

    private func makeFixture() throws -> FixtureBundle {
        let fixture = try MailV10FixtureBuilder(prefix: "cbl-display-limit")
        try fixture.addAccount(id: Self.accountID, name: "Personal", username: "owner@example.org")
        let inbox = try fixture.addMailbox(accountID: Self.accountID, path: "INBOX")
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 101, subject: "Harbour Update", senderAddress: "vance@harbour.example",
            senderName: "Elena Vance", toAddresses: [("owner@example.org", "Owner")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_100), mailboxID: inbox,
            conversationID: 101, internetMessageID: "harbour-101@example.org", plainBody: "First update."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 102, subject: "Follow-up", senderAddress: "vance@harbour.example",
            senderName: "Elena Vance", toAddresses: [("cole@pier.example", "Marcus Cole")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_200), mailboxID: inbox,
            conversationID: 102, internetMessageID: "harbour-102@example.org", plainBody: "Second update."
        ))
        try fixture.addEmail(SyntheticEmailSpec(
            rowID: 103, subject: "Other Sender", senderAddress: "billing@studio.example",
            senderName: "Studio Desk", toAddresses: [("owner@example.org", "Owner")],
            dateReceived: Date(timeIntervalSince1970: 1_782_000_300), mailboxID: inbox,
            conversationID: 103, internetMessageID: "studio-103@example.org", plainBody: "Unrelated."
        ))
        let accounts = ["accounts": ["personal": ["accountId": Self.accountID]]]
        let config = SmithConfig(domainConfigs: ["mail": try JSONSerialization.data(withJSONObject: accounts)])
        return FixtureBundle(fixture: fixture, config: config, index: MailIndex(version: "V10", url: fixture.indexURL))
    }

    @Test("from: and to: match Mail display names and address substrings without a Contact Card")
    func matchesDisplayNameAndAddressWithoutContactCard() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.locate = { env.index }

        guard case let .emails(_, fromName) = try reader.read(.search("from:Elena"), account: "personal",
                                                              allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(fromName.map(\.rowID) == [102, 101])

        guard case let .emails(_, fromDomain) = try reader.read(.search("from:harbour.example"), account: "personal",
                                                                allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(fromDomain.map(\.rowID) == [102, 101])

        guard case let .emails(_, toName) = try reader.read(.search("to:Marcus"), account: "personal",
                                                            allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(toName.map(\.rowID) == [102])
    }

    @Test("from: display-name fallback works even when Contacts access is denied")
    func displayNameWorksWhenContactsDenied() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(status: .denied)))
        reader.locate = { env.index }

        guard case let .emails(_, matches) = try reader.read(.search("from:Elena"), account: "personal",
                                                             allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(matches.map(\.rowID) == [102, 101])
    }

    @Test("from: still rejects ambiguous Contact Cards without guessing")
    func ambiguousContactsStillFailClosed() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        let cards = [
            ContactCard(id: "c1", displayName: "Elena Vance", emailHandles: ["elena1@example.test"]),
            ContactCard(id: "c2", displayName: "Elena Vance", emailHandles: ["elena2@example.test"])
        ]
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: cards)))
        reader.locate = { env.index }

        #expect(throws: SmithError.self) {
            _ = try reader.read(.search("from:Elena"), account: "personal", allAccounts: false)
        }
    }

    @Test("mail search --limit caps results newest-first and rejects non-positive limits")
    func searchSupportsLimit() throws {
        let env = try makeFixture()
        defer { env.fixture.cleanup() }
        var reader = MailReader(config: env.config, rule: nil,
                                resolver: ContactResolver(store: FixtureContactStore(cards: [])))
        reader.locate = { env.index }

        guard case let .emails(_, limited) = try reader.read(.search(["from:Elena"], limit: 1), account: "personal",
                                                             allAccounts: false) else {
            Issue.record("Expected email results")
            return
        }
        #expect(limited.map(\.rowID) == [102])

        #expect(throws: SmithError.self) {
            _ = try reader.read(.search(["from:Elena"], limit: 0), account: "personal", allAccounts: false)
        }
    }
}
